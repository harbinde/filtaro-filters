import FilterConvert
import FilterModel
import FilterPublish
import FilterSource
import FilterSyntax
import FilterVerify
import Foundation
import SafariRules

/// Stufe «umwandeln»: alle Quellen zerlegt und in Teile gewandelt.
public struct Umwandlung: Sendable {
    public let eingaben: [ConverterInput]
    public let ergebnisse: [DetailedConversion]
    /// Die Teile, so wie Safari sie bekommt (`Schreibweise`).
    public let teile: [RulePart]
    /// Dieselben Regeln, wie der Umwandler sie schrieb. Wer Domains lesen will (Schutzliste), nimmt diese.
    public let teileVorher: [RulePart]
    public let schreibweise: [Schreibweise.Datei]
    public let zeilen: Int
    public let ausblendzeilen: Int
    public let ungueltigeSelektoren: Int
    public let sekunden: Double
}

public struct GeprueftDatei: Sendable {
    public let einheit: AssemblyUnit
    public let datei: BuiltRuleFile
    public let budget: BudgetZeile
    public let kompilierung: KompilierErgebnis
}

/// Stufe «prüfen»: jede Einheit gebaut, im Budget und kompiliert, dazu die Wirkungsfälle.
public struct Pruefung: Sendable {
    public let dateien: [GeprueftDatei]
    public let wirkung: [WirkungsFall]
    public let sekunden: Double
}

public enum AusgabeErgebnis: Sendable {
    case geschrieben(Satz, Nachpruefung.Zusammenfassung)
    case unveraendert(version: Int)
}

public struct LaufErgebnis: Sendable {
    public var geladen: LoadReport?
    public var umwandlung: Umwandlung?
    public var pruefung: Pruefung?
    public var ausgabe: AusgabeErgebnis?
}

/// Die ganze Kette. Jede Stufe wirft `PipelineFehler`; die Ausgabe wird erst angefasst, wenn alles davor
/// durch ist, und selbst dann nur durch Austausch eines fertig geprüften Ordners.
public struct Pipeline: Sendable {
    public let opt: PipelineOptionen
    public init(_ opt: PipelineOptionen) { self.opt = opt }

    /// Läuft bis einschliesslich `bis`. Jede Stufe setzt die davor voraus und holt sie bei Bedarf nach.
    public func lauf(bis: Stufe) async throws -> LaufErgebnis {
        let uhr = ContinuousClock()
        let start = uhr.now
        var r = LaufErgebnis()
        // Vor dem Laden, damit ein fehlendes Manifest nicht erst nach Minuten auffällt.
        if bis >= .pruefen { _ = try Self.leseManifest(opt.vorherOrdner, pflicht: opt.vergleichPflicht) }
        r.geladen = try await laden()
        try pruefeTestfehler(nach: .laden)
        if bis >= .umwandeln { r.umwandlung = try await umwandeln(r.geladen!); try pruefeTestfehler(nach: .umwandeln) }
        if bis >= .pruefen { r.pruefung = try await pruefen(r.umwandlung!); try pruefeTestfehler(nach: .pruefen) }
        if bis >= .ausgeben {
            try pruefeTestfehler(nach: .pruefen)
            let dauer = (uhr.now - start).seconds
            r.ausgabe = try await ausgeben(geladen: r.geladen!, umwandlung: r.umwandlung!, pruefung: r.pruefung!, laufSekunden: dauer)
        }
        return r
    }

    /// Wirft, wenn der Lauf absichtlich an dieser Stufe scheitern soll (`testfehler`). Prüft, dass die Abwehr nichts durchlässt.
    func pruefeTestfehler(nach stufe: Stufe) throws {
        if opt.testfehler == stufe { throw PipelineFehler(stufe, "absichtlicher Testfehler: Der Lauf bricht nach dieser Stufe ab, es wird nichts veröffentlicht") }
    }

    // MARK: Laden

    public func laden() async throws -> LoadReport {
        guard !opt.registry.aktive.isEmpty else { throw PipelineFehler(.laden, "keine aktive Quelle in quellen.json") }
        let lader = SourceLoader(
            herkunft: opt.herkunft, cacheOrdner: opt.cacheOrdner, zeitgrenze: opt.ladeZeitgrenze, versuche: opt.ladeVersuche,
            pause: opt.ladePause, groessenFreigabe: opt.groessenFreigabe, jetzt: opt.jetzt, eigenerOrdner: opt.eigenerOrdner)
        do {
            let r = try await lader.load(opt.registry, nur: opt.nur)
            for q in r.sources {
                opt.log("laden: \(q.entry.id) \(q.files.count) Dateien, \(q.bytes) Bytes, Commit \(q.commit.prefix(10))" + (q.status == .frisch ? "" : " (Zwischenspeicher)"))
            }
            for m in r.meldungen { opt.log("MELDUNG \(m)") }
            return r
        } catch let e as LadeFehler {
            if case .lizenzGeaendert = e { throw PipelineFehler(.laden, e.description, exitCode: PipelineFehler.lizenzCode) }
            throw PipelineFehler(.laden, e.description)
        } catch {
            throw PipelineFehler(.laden, "\(error)")
        }
    }

    // MARK: Umwandeln

    public func umwandeln(_ geladen: LoadReport) async throws -> Umwandlung {
        let uhr = ContinuousClock()
        let start = uhr.now
        var eingaben: [ConverterInput] = []
        for q in geladen.sources {
            let id = q.entry.sourceID
            var zeilen: [ParsedLine] = []
            // Jede Datei für sich: `!#if` reicht höchstens bis zum Ende der Datei.
            for f in q.files { zeilen += FilterSyntax.parse(text: q.text(of: f), source: id, format: q.entry.format) }
            if q.entry.nurSeite { zeilen = zeilen.map(Self.nurSeite) }
            let home = q.entry.extension
            let plan = ExtensionPlan(
                source: id, format: q.entry.format, home: home, exceptionTargets: opt.ziele.filter { $0 != home },
                hideExceptionTargets: opt.ziele.filter { $0 != home && !opt.settings.networkOnly.contains($0) },
                selectorVerifier: opt.selektorPruefer)
            eingaben.append(ConverterInput(lines: zeilen, plan: plan))
        }
        let ergebnisse: [DetailedConversion]
        var settings = opt.settings
        do {
            if let pfad = opt.registry.linksOffen { settings.openLinkHosts.formUnion(try HostListe.lade(pfad, ordner: opt.eigenerOrdner).hosts) }
            ergebnisse = try await ListConverter.convertAll(eingaben, settings: settings)
        } catch {
            throw PipelineFehler(.umwandeln, "\(error)")
        }
        var ausblend = 0, ungueltig = 0, zeilenGesamt = 0
        for (e, c) in zip(eingaben, ergebnisse) {
            guard c.conversion.isBalanced, c.conversion.lineCount == e.lines.count else {
                throw PipelineFehler(.umwandeln, "\(e.plan.source): Bilanz geht nicht auf (\(c.conversion.lineCount) Zeilen, \(c.conversion.fates.values.reduce(0, +)) Schicksale)")
            }
            zeilenGesamt += e.lines.count
            ungueltig += c.conversion.fates[.invalidSelector] ?? 0
            for case .hide in e.lines { ausblend += 1 }
        }
        let anteil = ausblend == 0 ? 0 : Double(ungueltig) / Double(ausblend)
        opt.log("umwandeln: \(zeilenGesamt) Zeilen, \(ungueltig) ungültige Selektoren von \(ausblend) Ausblendzeilen (\(String(format: "%.3f", anteil * 100)) %)")
        if anteil > opt.hoechstAnteilUngueltigeSelektoren {
            throw PipelineFehler(.umwandeln, "\(ungueltig) von \(ausblend) Selektoren ungültig (\(String(format: "%.2f", anteil * 100)) %), erlaubt sind \(opt.hoechstAnteilUngueltigeSelektoren * 100) %")
        }
        let teile = ergebnisse.flatMap(\.conversion.parts)
        guard Set(teile.map(\.id)).count == teile.count else { throw PipelineFehler(.umwandeln, "Kennungen von Teilen doppelt") }
        var schreibweise = opt.schreibweise
        // Erwachsenenseiten sind ab Werk aus: Reicht der Platz nicht für alle Listen, warten sie.
        schreibweise.zuletzt.formUnion(geladen.sources.filter { $0.entry.kategorie == "adult" }.map(\.entry.sourceID))
        let neu: (teile: [RulePart], dateien: [Schreibweise.Datei])
        do {
            neu = try schreibweise.anwenden(teile)
            try Schreibweise.pruefe(neu.teile, gegen: teile)
        } catch { throw PipelineFehler(.umwandeln, "\(error)") }
        for d in neu.dateien {
            opt.log("umwandeln: \(d.name) mit allen Teilen \(d.bytesVorher) Bytes, umgeschrieben \(d.bytesNachher)" + (d.ganz ? "" : ", nur teilweise, \(d.domainsOhnePlatz) Domains ohne Platz"))
        }
        return Umwandlung(
            eingaben: eingaben, ergebnisse: ergebnisse, teile: neu.teile, teileVorher: teile, schreibweise: neu.dateien, zeilen: zeilenGesamt, ausblendzeilen: ausblend,
            ungueltigeSelektoren: ungueltig, sekunden: (uhr.now - start).seconds)
    }

    /// `nurSeite`: Aus jeder Sperre wird die Sperre des Hauptdokuments. Reine Hosts ergeben so eine einzige Regel mit allen Domains.
    static func nurSeite(_ zeile: ParsedLine) -> ParsedLine {
        guard case .network(var f, let l) = zeile, !f.isException, !f.badfilter else { return zeile }
        f.types = [.document]
        f.excludedTypes = []
        return .network(f, l)
    }

    // MARK: Prüfen

    public func pruefen(_ u: Umwandlung) async throws -> Pruefung {
        let uhr = ContinuousClock()
        let start = uhr.now
        try pruefeSchutzliste(u.teileVorher)
        try pruefeDateigroessen(u)
        let einheiten = Zusammensetzer.einheiten(u.teile)
        var dateien: [GeprueftDatei] = []
        var bekannt: [String: KompilierErgebnis] = [:]
        for e in einheiten {
            let datei: BuiltRuleFile
            do { datei = try Zusammensetzer.baue(e, aus: u.teile) } catch {
                throw PipelineFehler(.pruefen, "\(e.kennung): Regeln abgelehnt: \(error)")
            }
            let budget = Zusammensetzer.budget(e, datei, grenze: opt.budget)
            if !budget.ok {
                let beitraege = (try? Zusammensetzer.beitraege(e, aus: u.teile)) ?? []
                throw PipelineFehler(.pruefen, VerifyBudgetFehler.ueberschritten(budget, beitraege: beitraege).description)
            }
            // Gleiche Bytes kompilieren gleich: einmal genügt (zum Beispiel die Leerregel je Extension).
            let ergebnis: KompilierErgebnis
            if let alt = bekannt[datei.sha256] { ergebnis = alt } else {
                ergebnis = await opt.kompilierer.kompiliere(datei.data, name: e.kennung)
                bekannt[datei.sha256] = ergebnis
            }
            opt.log("pruefen: \(e.kennung): \(datei.ruleCount) Regeln, \(datei.matchAllConditionalRuleCount) mit .* und Bedingung, \(datei.byteCount) Bytes, \(ergebnis.beschreibung) (\(ergebnis.dauer.seconds.formatiert) s)")
            if !ergebnis.ok {
                var text = "\(e.kennung) lässt sich nicht kompilieren: \(ergebnis.beschreibung)"
                if let fund = await Halbierer.finde(in: datei.data, kompilierer: opt.kompilierer, name: e.name) {
                    text += ". Verdächtige Regel Nummer \(fund.index + 1) (\(fund.alleinFehlerhaft ? "scheitert auch allein" : "scheitert nur in der Nachbarschaft")): \(fund.regel.prefix(600))"
                }
                throw PipelineFehler(.pruefen, text)
            }
            dateien.append(GeprueftDatei(einheit: e, datei: datei, budget: budget, kompilierung: ergebnis))
        }
        var wirkung: [WirkungsFall] = []
        if opt.wirkungsfaelle {
            do { wirkung = try await Wirkung.laufen(pruefer: opt.selektorPruefer) } catch {
                throw PipelineFehler(.pruefen, "Wirkungsfälle: \(error)")
            }
            let schlecht = wirkung.filter { !$0.ok }
            opt.log("pruefen: Wirkungsfälle \(wirkung.count - schlecht.count) von \(wirkung.count) bestanden")
            if !schlecht.isEmpty {
                throw PipelineFehler(.pruefen, "Wirkungsfall fehlgeschlagen: " + schlecht.map { "\($0.nummer) \($0.name) (erwartet \($0.erwartet), war \($0.tatsaechlich))" }.joined(separator: "; "))
            }
        }
        return Pruefung(dateien: dateien, wirkung: wirkung, sekunden: (uhr.now - start).seconds)
    }

    /// Bricht ab, bevor eine Datei der App ihre Grenze erreicht. Die Einheiten unten prüfen jedes Fach für sich; in der App ergeben fünf davon zusammen «Protection».
    func pruefeDateigroessen(_ u: Umwandlung) throws {
        for d in u.schreibweise where d.bytesNachher > opt.dateiGrenze {
            let teile = try u.teile.filter { Schreibweise.dateiname($0.id) == d.name }.map { ($0.id.rawValue, try PartFile.data($0).count) }.sorted { $0.1 > $1.1 }
            throw PipelineFehler(.pruefen, "\(d.name) wird mit allen Teilen \(d.bytesNachher) Bytes gross, erlaubt sind \(opt.dateiGrenze) (die App nimmt höchstens \(RuleBudget.standard.maxBytes ?? 0)). "
                + "Grösste Teile: " + teile.prefix(5).map { "\($0.0) \($0.1)" }.joined(separator: ", "))
        }
    }

    /// Bricht ab, wenn eine Quelle eine der grossen Websites als ganze Seite sperren würde.
    func pruefeSchutzliste(_ teile: [RulePart]) throws {
        guard let pfad = opt.registry.schutzliste else { return }
        let liste: HostListe
        do { liste = try HostListe.lade(pfad, ordner: opt.eigenerOrdner) } catch { throw PipelineFehler(.pruefen, "\(error)") }
        let verstoesse = Schutzliste.verstoesse(teile, hosts: liste.hosts)
        opt.log("pruefen: Schutzliste mit \(liste.eintraege.count) Websites, \(verstoesse.count) Verstösse")
        if !verstoesse.isEmpty {
            throw PipelineFehler(.pruefen, "Geschützte Website als ganze Seite gesperrt: " + verstoesse.prefix(20).map(\.text).joined(separator: "; "))
        }
    }

    // MARK: Ausgeben

    public func ausgeben(geladen: LoadReport, umwandlung u: Umwandlung, pruefung p: Pruefung, laufSekunden: Double) async throws -> AusgabeErgebnis {
        guard let signierer = opt.signierer else {
            throw PipelineFehler(.ausgeben, "kein Signaturschlüssel (FILTARO_SIGNING_KEY, FILTARO_SIGNING_KEY_FILE oder --schluessel-datei)")
        }
        let jetzt = opt.jetzt()
        let alt = try Self.leseManifest(opt.vorherOrdner, pflicht: opt.vergleichPflicht)
        var angaben: [SourceID: TeilAngaben] = [:]
        var quellen: [Manifest.Quelle] = []
        var quellenBericht: [Bericht.QuelleBericht] = []
        for (q, (e, c)) in zip(geladen.sources, zip(u.eingaben, u.ergebnisse)) {
            let nicht = (c.conversion.fates[.unsupported] ?? 0) + (c.conversion.fates[.invalidSelector] ?? 0)
            angaben[q.entry.sourceID] = TeilAngaben(kategorie: q.entry.kategorie, sprache: q.entry.sprache, nichtUnterstuetzt: nicht, heimat: q.entry.extension)
            quellen.append(Manifest.Quelle(
                id: q.entry.id, name: q.entry.name, kategorie: q.entry.kategorie, sprache: q.entry.sprache, stand: q.stand, commit: q.commit,
                lizenz: q.entry.lizenz, lizenzUrl: q.entry.lizenzUrl, autoren: q.entry.autoren, sha256: q.sha256))
            quellenBericht.append(Bericht.QuelleBericht(
                id: q.entry.id, name: q.entry.name, commit: q.commit, stand: q.stand, lizenz: q.entry.lizenz,
                status: q.status == .frisch ? "frisch" : "zwischenspeicher: \(q.status)", zeilen: e.lines.count, nichtUnterstuetzt: nicht,
                ungueltigeSelektoren: c.conversion.fates[.invalidSelector] ?? 0))
        }
        quellen.sort { $0.id < $1.id }
        let summen = p.dateien.filter { $0.einheit.istAlles }.map {
            Manifest.Summe(extension: $0.einheit.name, regelnMax: $0.datei.ruleCount, regelnAllesMitBedingungMax: $0.datei.matchAllConditionalRuleCount, bytesMax: $0.datei.byteCount)
        }.sorted { $0.extension < $1.extension }
        let version = Manifest.neueVersion(jetzt: jetzt, vorher: alt?.version)
        let eingabe = Ausgeber.Eingabe(
            teile: u.teile, angaben: angaben, quellen: quellen, summen: summen,
            basisURL: opt.basisURL.replacingOccurrences(of: "{VERSION}", with: String(version)), version: version, jetzt: jetzt,
            gueltigAbApp: opt.gueltigAbApp)
        let satz: Satz
        do { satz = try Ausgeber.baue(eingabe, signierer: signierer) } catch { throw PipelineFehler(.ausgeben, "\(error)") }

        switch Vergleich.vergleiche(neu: satz.manifest, alt: alt, freigaben: opt.freigaben) {
        case .unveraendert:
            opt.log("ausgeben: nichts geändert gegenüber Version \(alt?.version ?? 0), nichts veröffentlicht")
            return .unveraendert(version: alt?.version ?? 0)
        case let .geaendert(befunde):
            if !befunde.isEmpty {
                throw PipelineFehler(.ausgeben, PublishFehler.vergleich(befunde).description + ". Freigabe nur von Hand: --freigabe <teil>=<erwartete Regeln>")
            }
        }

        // Bericht
        var gruende: [String: Int] = [:], schicksale: [String: Int] = [:], notizen: [String: Int] = [:]
        var beispiele: [String: [String]] = [:]
        for c in u.ergebnisse {
            for (g, n) in c.conversion.reasonCounts { gruende[g.code, default: 0] += n }
            if let n = c.conversion.fates[.invalidSelector], n > 0, c.conversion.reasonCounts[.invalidSelector] == nil { gruende[Reason.invalidSelector.code, default: 0] += n }
            for (f, n) in c.conversion.fates { schicksale[f.rawValue, default: 0] += n }
            for (k, n) in c.notes { notizen[k.rawValue, default: 0] += n }
            for (g, zeilen) in c.conversion.samples {
                for z in zeilen where (beispiele[g.code]?.count ?? 0) < 20 { beispiele[g.code, default: []].append("\(z.source):\(z.number) \(z.text.prefix(200))") }
            }
        }
        for d in u.schreibweise {
            notizen["bytesVorUmschreiben_\(d.name)"] = d.bytesVorher
            notizen["bytesNachUmschreiben_\(d.name)"] = d.bytesNachher
            if d.domainsOhnePlatz > 0 { notizen["domainsOhnePlatz_\(d.name)"] = d.domainsOhnePlatz }
        }
        let dateienBericht = p.dateien.map {
            Bericht.DateiBericht(
                name: $0.einheit.name, kombination: $0.einheit.label, regeln: $0.datei.ruleCount, regelnAllesMitBedingung: $0.datei.matchAllConditionalRuleCount,
                bytes: $0.datei.byteCount, kompiliert: $0.kompilierung.ok ? "ok" : $0.kompilierung.beschreibung, kompilierSekunden: $0.kompilierung.dauer.seconds,
                budgetOk: $0.budget.ok)
        }
        var aenderung: [Bericht.Aenderung] = []
        for t in satz.manifest.teile { aenderung.append(.init(ziel: t.id, alt: alt?.teile.first { $0.id == t.id }?.regeln, neu: t.regeln)) }
        for s in satz.manifest.summen { aenderung.append(.init(ziel: "Summe " + s.extension, alt: alt?.summen.first { $0.extension == s.extension }?.regelnMax, neu: s.regelnMax)) }
        let bericht = Bericht(
            version: version, erzeugt: Manifest.zeitstempel(jetzt), dauerSekunden: laufSekunden, quellen: quellenBericht, dateien: dateienBericht,
            wirkung: .init(gesamt: p.wirkung.count, bestanden: p.wirkung.filter(\.ok).count, fehlgeschlagen: p.wirkung.filter { !$0.ok }.map(\.name)),
            gruende: gruende, beispiele: beispiele, schicksale: schicksale, notizen: notizen, aenderung: aenderung, meldungen: geladen.meldungen)

        var nicht = ""
        for (e, c) in zip(u.eingaben, u.ergebnisse) {
            for (i, zeile) in e.lines.enumerated() {
                switch zeile {
                case let .unsupported(grund, l): nicht += "\(l.source):\(l.number)\t\(grund.code)\t\(l.text)\n"
                case let .hide(_, l) where c.lineFates[i] == .invalidSelector: nicht += "\(l.source):\(l.number)\t\(Reason.invalidSelector.code)\t\(l.text)\n"
                default: break
                }
            }
        }

        let oeffentlich = signierer.oeffentlichBase64
        let mindest = alt?.version ?? 0
        var zusammenfassung: Nachpruefung.Zusammenfassung?
        do {
            try Ausgeber.schreibe(satz, bericht: bericht, nichtUnterstuetzt: Data(nicht.utf8), nach: opt.ausgabeOrdner, roh: opt.rohAusgeben) { staging in
                zusammenfassung = try Nachpruefung.pruefe(ordner: staging, oeffentlich: oeffentlich, mindestVersion: mindest)
            }
        } catch { throw PipelineFehler(.ausgeben, "\(error)") }
        opt.log("ausgeben: Version \(version), \(satz.dateien.count) Teile, roh \(satz.bytesRoh) Bytes, gepackt \(satz.bytesGepackt) Bytes, Nachprüfung bestanden")
        return .geschrieben(satz, zusammenfassung!)
    }

    /// `nil` heisst: erster Lauf, kein Vergleich. Ein unlesbares Manifest bricht immer ab, ein fehlendes, wenn der Vergleich Pflicht ist:
    /// Sonst fiele die Sperre bei einem Einbruch still weg.
    static func leseManifest(_ ordner: URL?, pflicht: Bool) throws -> Manifest? {
        guard let ordner else { return nil }
        if !pflicht, !FileManager.default.fileExists(atPath: ordner.appendingPathComponent("manifest.json").path) { return nil }
        do { return try Manifest.lese(Data(contentsOf: ordner.appendingPathComponent("manifest.json"))) } catch {
            throw PipelineFehler(.ausgeben, "Manifest der letzten Ausgabe nicht lesbar, ohne Vergleich wird nichts veröffentlicht: \(error)")
        }
    }
}

extension Duration {
    public var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}

extension Double {
    public var formatiert: String { String(format: "%.1f", self) }
}
