import FilterConvert
import FilterModel
import FilterPublish
import FilterSource
import FilterVerify
import Foundation
import SafariRules

/// Die Regeln einer Sprachliste aus dem letzten veröffentlichten Stand, Byte für Byte so, wie sie dort stehen.
public struct Uebernahme: Sendable {
    public let quelle: Manifest.Quelle
    public let teile: [RulePart]
    /// Zeilen, die schon damals nicht umsetzbar waren.
    public let nichtUnterstuetzt: Int
    /// Version, in der diese Regeln zuletzt erneuert wurden. Fällt die Liste mehrere Tage aus, bleibt es die erste.
    public let version: Int
}

/// Eine Sprachliste, die dieser Lauf nicht erneuert. Ohne `uebernahme` fehlt sie ganz.
public struct Sprachausfall: Sendable {
    public let ausfall: Ausfall
    public let sprache: String?
    public var uebernahme: Uebernahme?
    /// Was dazu noch zu sagen ist, etwa warum auch der alte Stand nicht taugt.
    public var zusatz = ""

    public var hinweis: Manifest.Hinweis {
        let folge = uebernahme.map { "Regeln aus Version \($0.version) übernommen" } ?? "kein früherer Stand, die Sprache fehlt in dieser Version"
        return Manifest.Hinweis(quelle: ausfall.id, sprache: sprache, art: ausfall.art.rawValue, text: "\(ausfall.grund); \(zusatz.isEmpty ? folge : zusatz)", regelnAus: uebernahme?.version)
    }
}

extension Pipeline {
    /// Wandelt um und prüft. Liegt ein Fehler allein an Sprachlisten, treten deren Regeln aus dem letzten Stand an ihre Stelle, und es geht von vorn los.
    /// Jede Sprachliste kommt so höchstens zweimal dran: zuerst mit dem alten Stand, und taugt auch der nicht, ohne.
    func umwandelnUndPruefen(_ geladen: LoadReport, alt: Manifest?, bis: Stufe) async throws -> (Umwandlung, Pruefung?) {
        var aus: [String: Sprachausfall] = [:]
        func nimm(_ neue: [Ausfall]) async throws {
            for a in neue {
                if var schon = aus[a.id] {
                    guard schon.uebernahme != nil else { throw PipelineFehler(.pruefen, "Sprachliste \(a.id) scheitert, obwohl sie schon fehlt: \(a.grund)") }
                    schon.uebernahme = nil
                    schon.zusatz = "auch die Regeln aus dem letzten Stand taugen nicht (\(a.grund)), die Sprache fehlt in dieser Version"
                    aus[a.id] = schon
                } else { aus[a.id] = try await rueckgriff(a, alt: alt) }
                opt.log("MELDUNG Sprachliste \(aus[a.id]!.hinweis.quelle) (\(aus[a.id]!.hinweis.art)): \(aus[a.id]!.hinweis.text)")
            }
        }
        try await nimm(geladen.ausfaelle)
        while true {
            // Mit `nur` oder bei einem Ausfall des ganzen Netzes kann nichts übrig bleiben. Ein leerer Satz nähme allen alles weg.
            guard geladen.sources.contains(where: { aus[$0.entry.id] == nil }) else { throw PipelineFehler(.laden, "keine Quelle liess sich erneuern: " + aus.values.map { "\($0.ausfall.id): \($0.ausfall.grund)" }.sorted().joined(separator: "; ")) }
            do {
                let u = try await umwandeln(geladen, ausfaelle: aus.values.sorted { $0.ausfall.id < $1.ausfall.id }, alt: alt)
                try pruefeTestfehler(nach: .umwandeln)
                guard bis >= .pruefen else { return (u, nil) }
                let spruenge = self.spruenge(u, geladen: geladen, alt: alt)
                if !spruenge.isEmpty { try await nimm(spruenge); continue }
                return (u, try await pruefen(u))
            } catch let e as PipelineFehler where !e.sprachen.isEmpty { try await nimm(e.sprachen) }
        }
    }

    /// Sprachlisten, deren Regelzahl gegenüber dem letzten Stand springt. Dieselben Grenzen wie beim Vergleich vor der Ausgabe, auch dieselben Freigaben.
    func spruenge(_ u: Umwandlung, geladen: LoadReport, alt: Manifest?) -> [Ausfall] {
        guard let alt else { return [] }
        var out: [Ausfall] = []
        for q in geladen.sources where q.entry.istSprachliste && !u.ausfaelle.contains(where: { $0.ausfall.id == q.entry.id }) {
            let neu = Dictionary(uniqueKeysWithValues: u.teile.filter { $0.source == q.entry.sourceID }.map {
                ($0.id.rawValue, Vergleich.Zahlen(regeln: $0.regelZahl, ausnahmen: $0.groups.networkExceptions.count))
            })
            let befunde = Vergleich.teile(neu: neu, alt: alt.teile.filter { $0.quelle == q.entry.id }, freigaben: opt.freigaben)
            guard !befunde.isEmpty else { continue }
            out.append(Ausfall(id: q.entry.id, art: befunde.allSatisfy { $0.art == .zuwachs } ? .zuwachs : .einbruch,
                               grund: befunde.map(\.text).joined(separator: ", ") + " (gewollt? Dann freigeben: " + befunde.map { "\($0.ziel)\($0.art == .ausnahmenEinbruch ? "/ausnahmen" : "")=\($0.neu)" }.joined(separator: " ") + ")"))
        }
        return out
    }

    /// Holt die Teile einer Sprachliste aus dem letzten Stand: aus seinem Ordner, sonst von der Adresse im Manifest. Jeder Teil muss zu den Prüfsummen im
    /// Manifest passen.
    ///
    /// Gibt es keinen Stand, ist ein Teil dort nicht mehr zu finden oder beschädigt, fehlt die Sprache in diesem Lauf. Antwortet der Server nur gerade nicht,
    /// bricht der Lauf ab: Der nächste in ein paar Stunden holt ihn, und niemand verliert eine Sprache wegen einer kurzen Störung.
    func rueckgriff(_ a: Ausfall, alt: Manifest?) async throws -> Sprachausfall {
        let sprache = opt.registry.quellen.first { $0.id == a.id }?.sprache
        var out = Sprachausfall(ausfall: a, sprache: sprache)
        guard let alt, let quelle = alt.quellen.first(where: { $0.id == a.id }) else { return out }
        let angaben = alt.teile.filter { $0.quelle == a.id }
        guard !angaben.isEmpty else { return out }
        var teile: [RulePart] = []
        for t in angaben {
            do { teile.append(try await alterTeil(t)) } catch let e as AlterTeilFehler {
                out.zusatz = "\(t.id) aus dem letzten Stand \(e.text), die Sprache fehlt in dieser Version"
                return out
            }
        }
        let version = alt.hinweise?.first { $0.quelle == a.id }?.regelnAus ?? alt.version
        out.uebernahme = Uebernahme(quelle: quelle, teile: teile, nichtUnterstuetzt: angaben.map(\.nichtUnterstuetzt).max() ?? 0, version: version)
        return out
    }

    /// Der Teil ist dauerhaft nicht zu gebrauchen.
    struct AlterTeilFehler: Error { let text: String }

    /// Ein Teil des letzten Stands, mit geprüften Bytes.
    func alterTeil(_ t: Manifest.Teil) async throws -> RulePart {
        let gepackt: Data
        if let d = opt.vorherOrdner.flatMap({ try? Data(contentsOf: $0.appendingPathComponent(t.sha256 + ".ftr.z")) }) { gepackt = d } else {
            guard let url = URL(string: t.url) else { throw AlterTeilFehler(text: "hat keine lesbare Adresse") }
            do {
                guard let d = try await lader.datei(url) else { throw AlterTeilFehler(text: "ist nicht mehr zu finden (\(t.url))") }
                gepackt = d
            } catch let e as AlterTeilFehler { throw e } catch {
                throw PipelineFehler(.laden, "\(t.id) aus dem letzten Stand ist gerade nicht zu holen: \(error)")
            }
        }
        guard gepackt.count == t.bytesGepackt, Verpackung.sha256(gepackt) == t.sha256Gepackt, let (blocker, _) = Zusammensetzer.ziel(von: PartID(rawValue: t.id)) else {
            throw AlterTeilFehler(text: "ist beschädigt")
        }
        do {
            let roh = try Verpackung.entpacke(gepackt, hoechstens: min(t.bytes, 64 << 20))
            guard roh.count == t.bytes, Verpackung.sha256(roh) == t.sha256 else { throw AlterTeilFehler(text: "ist beschädigt") }
            let teil = try PartFile.lese(roh, quelle: SourceID(t.quelle), blocker: blocker, nurAusnahmen: t.nurAusnahmen)
            guard teil.id.rawValue == t.id, teil.regelZahl == t.regeln else { throw AlterTeilFehler(text: "passt nicht zu seinem Eintrag") }
            return teil
        } catch let e as AlterTeilFehler { throw e } catch { throw AlterTeilFehler(text: "ist nicht lesbar (\(error))") }
    }
}
