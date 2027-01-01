import CryptoKit
import FilterModel
import Foundation

/// Wohin die Anfragen gehen. Die Adressen sind austauschbar, damit der Lauf auch gegen einen lokalen Server geht.
public struct Herkunft: Sendable {
    /// GitHub-API, zum Auflösen des Commits eines Zweigs (`/repos/<repo>/commits/<zweig>`).
    public var api: URL
    /// Rohdateien (`/<repo>/<commit>/<pfad>`).
    public var raw: URL
    /// Ersatz für die Grundadressen von Quellen ohne GitHub-Repo (`adresse`): Dateien liegen unter `<direkt>/<Kennung>/<Datei>`.
    /// `nil`: die Adresse aus `quellen.json` gilt.
    public var direkt: URL?

    public init(api: URL, raw: URL, direkt: URL? = nil) {
        self.api = api
        self.raw = raw
        self.direkt = direkt
    }

    public static let github = Herkunft(api: URL(string: "https://api.github.com")!, raw: URL(string: "https://raw.githubusercontent.com")!)

    public static func lokal(port: UInt16) -> Herkunft {
        let u = URL(string: "http://127.0.0.1:\(port)")!
        return Herkunft(api: u, raw: u, direkt: u.appendingPathComponent("direkt"))
    }
}

public struct LoadedFile: Sendable, Hashable {
    /// Pfad im Repo.
    public let pfad: String
    public let data: Data
}

public enum LoadStatus: Sendable, Equatable {
    /// Gerade geladen.
    case frisch
    /// Die Quelle war nicht erreichbar oder unplausibel; der letzte gute Stand wird weiterverwendet.
    case zwischenspeicher(grund: String, alterTage: Int)
}

/// Alle Dateien einer Quelle, vom selben Commit.
public struct LoadedSource: Sendable {
    public let entry: SourceEntry
    /// In der Reihenfolge von `quellen.json`.
    public let files: [LoadedFile]
    public let commit: String
    /// Zeitpunkt des Commits, `JJJJMMTThhmm`.
    public let stand: String
    /// SHA-256 über Pfad und Inhalt aller Dateien in dieser Reihenfolge.
    public let sha256: String
    public let bytes: Int
    public let status: LoadStatus
    /// Was `auswahl` wegliess. `files` enthält dann nur noch das Übrige, `sha256` und `bytes` gelten für die geladene Liste.
    public var auswahl: Auswahl.Ergebnis? = nil

    /// Die Dateien einer Gruppe, so wie `quellen.json` sie ordnet.
    public func text(of file: LoadedFile) -> String { String(decoding: file.data, as: UTF8.self) }
}

public struct LoadReport: Sendable {
    public let sources: [LoadedSource]
    /// Meldungen, die der Lauf nicht abbrechen, aber zeigen soll.
    public let meldungen: [String]
    /// Sprachlisten, die sich nicht laden liessen. Alle anderen Quellen brechen den Lauf ab.
    public var ausfaelle: [Ausfall] = []
}

/// Fehler, die den Lauf abbrechen, bei einer Sprachliste nur ihren Teil davon (`LoadReport.ausfaelle`).
public enum LadeFehler: Error, CustomStringConvertible, Equatable {
    /// Weder erreichbar noch im Zwischenspeicher.
    case quelleNichtVerfuegbar(id: String, grund: String)
    /// Der Zwischenspeicher ist älter als die erlaubten Tage (nach 7 Tagen rot).
    case quelleVeraltet(id: String, tage: Int, grund: String)
    /// Eine Pflichtzeile im Kopf fehlt (Lizenz). Nicht weiterverwenden, melden.
    case lizenzGeaendert(id: String, fehlt: String)
    /// Die Lizenzdatei des Repos hat einen anderen Text als der geprüfte Stand.
    case lizenzDateiGeaendert(id: String, datei: String, sha256: String)
    /// Ein Stück unter fremder Lizenz liess sich nicht sauber herausnehmen, oder ein neuer Hinweis auf eine fremde Herkunft steht in der Liste.
    case herkunftUngeklaert(id: String, grund: String)

    public var description: String {
        switch self {
        case let .quelleNichtVerfuegbar(id, grund): "Quelle \(id): \(grund); kein Zwischenspeicher"
        case let .quelleVeraltet(id, tage, grund): "Quelle \(id): \(grund); letzter guter Stand \(tage) Tage alt"
        case let .lizenzGeaendert(id, fehlt): "Quelle \(id): Lizenzzeile fehlt im Kopf («\(fehlt)»)"
        case let .lizenzDateiGeaendert(id, datei, sha256): "Quelle \(id): \(datei) hat einen anderen Text als der geprüfte Stand (jetzt \(sha256))"
        case let .herkunftUngeklaert(id, grund): "Quelle \(id): \(grund)"
        }
    }
}

extension LadeFehler {
    var art: Ausfall.Art {
        switch self {
        case .quelleNichtVerfuegbar, .quelleVeraltet: .nichtErreichbar
        case .lizenzGeaendert, .lizenzDateiGeaendert: .lizenz
        case .herkunftUngeklaert: .herkunft
        }
    }
}

/// Grund, warum geladene Daten nicht taugen. Nur intern: Daraus wird der Rückgriff auf den Zwischenspeicher.
struct Unplausibel: Error, CustomStringConvertible {
    let grund: String
    var description: String { grund }
}

/// Lädt alle Quellen eines Laufs und prüft sie auf Plausibilität.
public struct SourceLoader: Sendable {
    public var herkunft: Herkunft
    public var cacheOrdner: URL
    /// Zeitgrenze je Anfrage in Sekunden.
    public var zeitgrenze: TimeInterval
    public var versuche: Int
    public var pause: Duration
    /// So viele Tage darf der Zwischenspeicher alt sein, bevor der Lauf rot wird.
    public var maxAlterTage: Int
    /// Quellen, deren Grösse sich um mehr als die Hälfte ändern darf (Freigabe von Hand).
    public var groessenFreigabe: Set<String>
    public var jetzt: @Sendable () -> Date
    /// Token für die GitHub-API (60 Anfragen je Stunde ohne, 1000 mit). Geht nur an `api.github.com`, nie an Rohdateien oder andere Hosts.
    public var apiToken: String?
    /// Ordner von `quellen.json`: Hier liegen die eigenen Listen (`eigen`).
    public var eigenerOrdner: URL?

    public init(
        herkunft: Herkunft = .github, cacheOrdner: URL, zeitgrenze: TimeInterval = 60, versuche: Int = 3, pause: Duration = .seconds(5),
        maxAlterTage: Int = 7, groessenFreigabe: Set<String> = [], jetzt: @escaping @Sendable () -> Date = { Date() },
        apiToken: String? = ProcessInfo.processInfo.environment["GITHUB_TOKEN"], eigenerOrdner: URL? = nil
    ) {
        self.herkunft = herkunft
        self.cacheOrdner = cacheOrdner
        self.zeitgrenze = zeitgrenze
        self.versuche = max(1, versuche)
        self.pause = pause
        self.maxAlterTage = maxAlterTage
        self.groessenFreigabe = groessenFreigabe
        self.jetzt = jetzt
        self.apiToken = apiToken
        self.eigenerOrdner = eigenerOrdner
    }

    public func load(_ registry: SourceRegistry, nur: Set<String>? = nil) async throws -> LoadReport {
        let session = URLSession(configuration: konfiguration())
        defer { session.finishTasksAndInvalidate() }
        var commits: [String: Result<(sha: String, stand: String), LadeFehlerIntern>] = [:]
        var out: [LoadedSource] = []
        var meldungen: [String] = []
        var ausfaelle: [Ausfall] = []
        let aktive = registry.aktive
        // Eine Ableitung braucht die Quelle, aus der sie stammt, auch wenn nur sie gewünscht ist.
        let gebraucht: Set<String>? = nur.map { gewuenscht in gewuenscht.union(aktive.compactMap { gewuenscht.contains($0.id) ? $0.ableitung?.von : nil }) }
        for entry in aktive where entry.ableitung == nil && (gebraucht == nil || gebraucht!.contains(entry.id)) {
            if entry.eigen { out.append(try ausgewaehlt(eigene(entry))); continue }
            do {
                let (geladen, meldung) = try await lade(entry, commits: &commits, session: session)
                out.append(geladen)
                if let meldung { meldungen.append(meldung) }
            } catch let e as Ladeabbruch {
                guard entry.istSprachliste else { throw e.fehler }
                ausfaelle.append(Ausfall(id: entry.id, art: e.art, grund: String(e.fehler.description.dropFirst("Quelle \(entry.id): ".count))))
            }
        }
        for entry in aktive where entry.ableitung != nil && (nur == nil || nur!.contains(entry.id)) {
            guard let a = entry.ableitung, let i = out.firstIndex(where: { $0.entry.id == a.von }) else {
                throw LadeFehler.quelleNichtVerfuegbar(id: entry.id, grund: "Quelle \(entry.ableitung?.von ?? "?") nicht geladen")
            }
            let eltern = out[i]
            let eigen = try eigene(entry)
            let ergebnis = Self.ableiten(a, aus: eltern.files)
            meldungen += ergebnis.meldungen.map { "Quelle \(entry.id): \($0)" }
            let dateien = ergebnis.abschnitte + eigen.files
            let roh = try bauen(entry, dateien, commit: ("", ""), status: eltern.status)
            out.append(try bauen(entry, dateien, commit: ("abl-" + roh.sha256.prefix(40), max(eltern.stand, eigen.stand)), status: eltern.status))
            if a.abziehen, ergebnis.uebernommen > 0 {
                out[i] = try bauen(eltern.entry, ergebnis.elternOhne, commit: (eltern.commit, eltern.stand), status: eltern.status)
            }
        }
        let reihenfolge = Dictionary(uniqueKeysWithValues: registry.quellen.enumerated().map { ($1.id, $0) })
        out = out.filter { nur == nil || nur!.contains($0.entry.id) }.sorted { reihenfolge[$0.entry.id]! < reihenfolge[$1.entry.id]! }
        return LoadReport(sources: out, meldungen: meldungen, ausfaelle: ausfaelle)
    }

    /// Warum eine Quelle nicht zu gebrauchen ist, samt Art für die Meldung.
    private struct Ladeabbruch: Error {
        let art: Ausfall.Art
        let fehler: LadeFehler
    }

    /// Lädt und prüft eine Quelle. Ist sie nicht erreichbar oder unplausibel, gilt der Zwischenspeicher, und die Meldung sagt es.
    private func lade(
        _ entry: SourceEntry, commits: inout [String: Result<(sha: String, stand: String), LadeFehlerIntern>], session: URLSession
    ) async throws -> (LoadedSource, meldung: String?) {
        let vorher = leseStand(entry)
        do {
            let geladen: LoadedSource
            var commitDerListe: String?
            if let adresse = entry.adresse {
                let (dateien, stand) = try await direktHolen(entry, adresse: adresse, session: session)
                // Ohne Commit ist der Inhalt der Stand: Die Kennung ist seine Prüfsumme.
                let roh = try bauen(entry, dateien, commit: ("", stand), status: .frisch)
                geladen = try bauen(entry, dateien, commit: ("url-" + roh.sha256.prefix(40), stand), status: .frisch)
            } else {
                let commit: (sha: String, stand: String)
                if let bekannt = commits[entry.repo] {
                    commit = try bekannt.get()
                } else {
                    do {
                        commit = try await commitAufloesen(entry, session: session)
                        commits[entry.repo] = .success(commit)
                    } catch let e as LadeFehlerIntern {
                        commits[entry.repo] = .failure(e)
                        throw e
                    }
                }
                let dateien = try await dateienHolen(entry, commit: commit.sha, session: session)
                commitDerListe = commit.sha
                geladen = try bauen(entry, dateien, commit: commit, status: .frisch)
            }
            try pruefePlausibel(geladen, vorher: vorher)
            try pruefeKopf(geladen)
            // Nach der Liste: Liefert der Server gerade überall eine Wartungsseite, ist das keine geänderte Lizenz.
            if let l = entry.lizenzDatei, let commitDerListe { try await pruefeLizenzDatei(l, entry, commit: commitDerListe, session: session) }
            // Erst auswählen, dann speichern: Was sich nicht auswählen lässt, wird nie zum letzten guten Stand.
            let uebrig = try ausgewaehlt(geladen)
            try speichere(geladen)
            return (uebrig, nil)
        } catch let fehler as LadeFehler {
            throw Ladeabbruch(art: fehler.art, fehler: fehler)
        } catch {
            let grund = "\(error)"
            let art: Ausfall.Art = error is Unplausibel ? .unlesbar : .nichtErreichbar
            guard let vorher, let gespeichert = leseCache(entry, stand: vorher) else {
                throw Ladeabbruch(art: art, fehler: .quelleNichtVerfuegbar(id: entry.id, grund: grund))
            }
            let alter = max(0, Int(jetzt().timeIntervalSince(vorher.geladenAm) / 86_400))
            if alter > maxAlterTage { throw Ladeabbruch(art: art, fehler: .quelleVeraltet(id: entry.id, tage: alter, grund: grund)) }
            let gestern = LoadedSource(
                entry: entry, files: gespeichert, commit: vorher.commit, stand: vorher.stand, sha256: vorher.sha256,
                bytes: vorher.bytes, status: .zwischenspeicher(grund: grund, alterTage: alter))
            do {
                return (try ausgewaehlt(gestern), "Quelle \(entry.id): \(grund); weiter mit dem Stand von vor \(alter) Tagen (Commit \(vorher.commit.prefix(10)))")
            } catch let e as Unplausibel {
                throw Ladeabbruch(art: art, fehler: .quelleNichtVerfuegbar(id: entry.id, grund: "\(grund); auch am letzten guten Stand: \(e)"))
            } catch let fehler as LadeFehler { throw Ladeabbruch(art: fehler.art, fehler: fehler) }
        }
    }

    /// Holt eine einzelne Datei, mit denselben Versuchen wie eine Liste. `nil`: Der Server sagt, dass es sie nicht gibt. Nur verschlüsselt, ausser vom
    /// eigenen Rechner.
    public func datei(_ url: URL) async throws -> Data? {
        guard url.scheme == "https" || (url.scheme == "http" && url.host == "127.0.0.1") else { return nil }
        let session = URLSession(configuration: konfiguration())
        defer { session.finishTasksAndInvalidate() }
        do { return try await hole(url, session: session) } catch let LadeFehlerIntern.status(code, _) where (400..<500).contains(code) && code != 408 && code != 429 { return nil }
    }

    // MARK: Abgeleitete Quellen

    /// Schneidet die Abschnitte einer `Ableitung` aus den Dateien der Elternquelle. Fehlt ein Abschnitt oder liegt seine Grösse ausserhalb
    /// der Grenzen, kommt eine Meldung und der Abschnitt wird übersprungen: Der Lauf bricht nicht ab.
    ///
    /// - `abschnitte`: je übernommenem Abschnitt eine Datei mit gleich vielen Zeilen wie das Original, ausserhalb des Abschnitts leer.
    /// - `elternOhne`: die Dateien der Elternquelle ohne die übernommenen Zeilen (die Kopfzeile des Abschnitts bleibt).
    static func ableiten(_ a: Ableitung, aus dateien: [LoadedFile]) -> (abschnitte: [LoadedFile], elternOhne: [LoadedFile], uebernommen: Int, meldungen: [String]) {
        var meldungen: [String] = []
        var eltern = dateien.map { String(decoding: $0.data, as: UTF8.self).components(separatedBy: "\n") }
        var abschnitte: [LoadedFile] = []
        func gleich(_ x: String, _ y: String) -> Bool { x.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == y.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        for x in a.abschnitte {
            guard let d = dateien.firstIndex(where: { $0.pfad.split(separator: "/").last.map(String.init) == x.datei }) else {
                meldungen.append("\(x.datei) fehlt, Abschnitt «\(x.beginn)» übersprungen")
                continue
            }
            let zeilen = eltern[d]
            guard let von = zeilen.firstIndex(where: { gleich($0, x.beginn) }) else {
                meldungen.append("Abschnitt «\(x.beginn)» fehlt in \(x.datei), übersprungen")
                continue
            }
            var bis = zeilen.count
            if let ende = x.ende {
                guard let e = zeilen[(von + 1)...].firstIndex(where: { gleich($0, ende) }) else {
                    meldungen.append("Ende «\(ende)» des Abschnitts «\(x.beginn)» fehlt in \(x.datei), übersprungen")
                    continue
                }
                bis = e
            }
            let inhalt = zeilen[(von + 1)..<bis].filter { z in
                guard let c = z.first(where: { $0 != " " && $0 != "\t" && $0 != "\r" }) else { return false }
                return c != "!" && c != "["
            }.count
            guard (x.mindestens...x.hoechstens).contains(inhalt) else {
                meldungen.append("Abschnitt «\(x.beginn)» in \(x.datei) hat \(inhalt) Zeilen statt \(x.mindestens) bis \(x.hoechstens), übersprungen")
                continue
            }
            let nur = zeilen.indices.map { ($0 > von && $0 < bis) ? zeilen[$0] : "" }
            abschnitte.append(LoadedFile(pfad: dateien[d].pfad, data: Data(nur.joined(separator: "\n").utf8)))
            for k in (von + 1)..<bis { eltern[d][k] = "" }
        }
        let ohne = zip(dateien, eltern).map { LoadedFile(pfad: $0.pfad, data: Data($1.joined(separator: "\n").utf8)) }
        return (abschnitte, ohne, abschnitte.count, meldungen)
    }

    // MARK: Eigene Listen

    /// Liest eine eigene Liste neben `quellen.json`. Ohne Rückgriff auf einen früheren Stand: Fehlt die Datei oder taugt sie nicht, ist
    /// das ein Fehler im eigenen Repo und der Lauf bricht ab. Die Grösse darf sich frei ändern.
    func eigene(_ entry: SourceEntry) throws -> LoadedSource {
        guard let eigenerOrdner else { throw LadeFehler.quelleNichtVerfuegbar(id: entry.id, grund: "Ordner der eigenen Listen unbekannt") }
        var dateien: [LoadedFile] = []
        var stand = ""
        for pfad in entry.gruppen.flatMap({ g in g.dateien.map { g.pfad($0) } }) {
            guard let daten = try? Data(contentsOf: eigenerOrdner.appendingPathComponent(pfad)) else {
                throw LadeFehler.quelleNichtVerfuegbar(id: entry.id, grund: "\(pfad) fehlt")
            }
            dateien.append(LoadedFile(pfad: pfad, data: daten))
            stand = max(stand, Self.standImKopf(daten))
        }
        do {
            let roh = try bauen(entry, dateien, commit: ("", ""), status: .frisch)
            let s = try bauen(entry, dateien, commit: ("eigen-" + roh.sha256.prefix(40), stand.isEmpty ? "000000000000" : stand), status: .frisch)
            try pruefePlausibel(s, vorher: nil)
            try pruefeKopf(s)
            return s
        } catch let e as Unplausibel { throw LadeFehler.quelleNichtVerfuegbar(id: entry.id, grund: e.description) }
    }

    /// `! Stand: 2026-12-27` als `202612270000`.
    static func standImKopf(_ daten: Data) -> String {
        for zeile in String(decoding: daten.prefix(4096), as: UTF8.self).split(separator: "\n") where zeile.hasPrefix("! Stand: ") {
            let ziffern = zeile.dropFirst(9).filter(\.isNumber)
            if ziffern.count == 8 { return ziffern + "0000" }
        }
        return ""
    }

    // MARK: Netz

    private func konfiguration() -> URLSessionConfiguration {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = zeitgrenze
        c.timeoutIntervalForResource = zeitgrenze * 2
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpAdditionalHeaders = ["User-Agent": "filtaro-filter"]
        return c
    }

    /// Eine Anfrage mit Versuchen. 4xx ausser 408 und 429 wiederholt nicht.
    func hole(_ url: URL, accept: String? = nil, session: URLSession) async throws -> Data {
        try await holeMitKopf(url, accept: accept, session: session).0
    }

    func holeMitKopf(_ url: URL, accept: String? = nil, session: URLSession) async throws -> (Data, HTTPURLResponse) {
        var letzter: LadeFehlerIntern = .netz("keine Antwort")
        for versuch in 1...versuche {
            var req = URLRequest(url: url, timeoutInterval: zeitgrenze)
            if let accept { req.setValue(accept, forHTTPHeaderField: "Accept") }
            if let apiToken, !apiToken.isEmpty, url.host == "api.github.com" { req.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization") }
            do {
                let (data, antwort) = try await session.data(for: req)
                guard let http = antwort as? HTTPURLResponse else { throw LadeFehlerIntern.netz("keine HTTP-Antwort") }
                if http.statusCode == 200 { return (data, http) }
                letzter = .status(http.statusCode, url.path)
                if (400..<500).contains(http.statusCode), http.statusCode != 408, http.statusCode != 429 { throw letzter }
            } catch let e as LadeFehlerIntern {
                letzter = e
                if case let .status(code, _) = e, (400..<500).contains(code), code != 408, code != 429 { throw e }
            } catch {
                letzter = .netz("\((error as NSError).localizedDescription) (\(url.path))")
            }
            if versuch < versuche { try await Task.sleep(for: pause) }
        }
        throw letzter
    }

    func commitAufloesen(_ entry: SourceEntry, session: URLSession) async throws -> (sha: String, stand: String) {
        let url = herkunft.api.appendingPathComponent("repos/\(entry.repo)/commits/\(entry.zweig)")
        let data = try await hole(url, accept: "application/vnd.github+json", session: session)
        guard let objekt = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let sha = objekt["sha"] as? String,
              sha.count == 40, sha.allSatisfy({ $0.isHexDigit })
        else { throw LadeFehlerIntern.netz("Commit von \(entry.repo) nicht lesbar") }
        var stand = "000000000000"
        if let c = (objekt["commit"] as? [String: Any])?["committer"] as? [String: Any], let datum = c["date"] as? String {
            stand = String(datum.filter(\.isNumber).prefix(12))
        }
        return (sha, stand)
    }

    /// Quelle ohne GitHub-Repo: jede Datei von `<adresse><pfad>`. Stand ist der Zeitpunkt der letzten Änderung, den der Server nennt
    /// (Kopfzeile `Last-Modified`), sonst `000000000000`.
    private func direktHolen(_ entry: SourceEntry, adresse: String, session: URLSession) async throws -> ([LoadedFile], String) {
        guard var basis = URL(string: adresse) else { throw LadeFehlerIntern.netz("Adresse von \(entry.id) unlesbar") }
        if let direkt = herkunft.direkt { basis = direkt.appendingPathComponent(entry.id, isDirectory: true) }
        var out: [LoadedFile] = []
        var spaetester = ""
        for g in entry.gruppen {
            for d in g.dateien {
                let (daten, kopf) = try await holeMitKopf(basis.appendingPathComponent(g.pfad(d)), session: session)
                out.append(LoadedFile(pfad: g.pfad(d), data: daten))
                if let s = kopf.value(forHTTPHeaderField: "Last-Modified"), let datum = Self.httpDatum(s) { spaetester = max(spaetester, datum) }
            }
        }
        return (out, spaetester.isEmpty ? "000000000000" : spaetester)
    }

    /// `Sun, 27 Dec 2026 13:35:16 GMT` als `JJJJMMTThhmm`.
    static func httpDatum(_ text: String) -> String? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "GMT")
        f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        guard let d = f.date(from: text) else { return nil }
        let o = DateFormatter()
        o.locale = Locale(identifier: "en_US_POSIX")
        o.timeZone = TimeZone(identifier: "UTC")
        o.dateFormat = "yyyyMMddHHmm"
        return o.string(from: d)
    }

    private func dateienHolen(_ entry: SourceEntry, commit: String, session: URLSession) async throws -> [LoadedFile] {
        let pfade = entry.gruppen.flatMap { g in g.dateien.map { g.pfad($0) } }
        var out: [LoadedFile?] = Array(repeating: nil, count: pfade.count)
        var start = 0
        while start < pfade.count {
            let bis = min(start + 8, pfade.count)
            try await withThrowingTaskGroup(of: (Int, Data).self) { gruppe in
                for i in start..<bis {
                    let url = herkunft.raw.appendingPathComponent("\(entry.repo)/\(commit)/\(pfade[i])")
                    gruppe.addTask { (i, try await self.hole(url, session: session)) }
                }
                for try await (i, daten) in gruppe { out[i] = LoadedFile(pfad: pfade[i], data: daten) }
            }
            start = bis
        }
        return out.compactMap { $0 }
    }

    // MARK: Prüfen

    func bauen(_ entry: SourceEntry, _ dateien: [LoadedFile], commit: (sha: String, stand: String), status: LoadStatus) throws -> LoadedSource {
        var hash = SHA256()
        var bytes = 0
        for d in dateien {
            hash.update(data: Data(d.pfad.utf8))
            hash.update(data: Data([0]))
            hash.update(data: d.data)
            bytes += d.data.count
        }
        return LoadedSource(entry: entry, files: dateien, commit: commit.sha, stand: commit.stand, sha256: Self.hex(hash.finalize()), bytes: bytes, status: status)
    }

    /// HTML statt Liste, kein UTF-8, zu wenige Zeilen, Grösse ausserhalb von 50 bis 200 % des letzten Stands.
    func pruefePlausibel(_ s: LoadedSource, vorher: GespeicherterStand?) throws {
        var inhalt = 0
        for d in s.files {
            if d.data.contains(0) { throw Unplausibel(grund: "\(d.pfad): enthält Nullbytes") }
            guard let text = String(data: d.data, encoding: .utf8) else { throw Unplausibel(grund: "\(d.pfad): kein gültiges UTF-8") }
            let kopf = text.prefix(2048).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if kopf.hasPrefix("<!doctype") || kopf.hasPrefix("<html") || kopf.contains("<html") || kopf.hasPrefix("<?xml") || kopf.contains("<head>") {
                throw Unplausibel(grund: "\(d.pfad): HTML statt Liste")
            }
            for zeile in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
                guard let c = zeile.first(where: { $0 != " " && $0 != "\t" }) else { continue }
                if s.entry.format == .abp, c == "!" || c == "[" { continue }
                if s.entry.format != .abp, c == "#" || c == "!" { continue }
                inhalt += 1
            }
        }
        if inhalt < s.entry.mindestZeilen {
            throw Unplausibel(grund: "nur \(inhalt) Zeilen mit Inhalt, mindestens \(s.entry.mindestZeilen) erwartet")
        }
        if let vorher, vorher.bytes > 0, !groessenFreigabe.contains(s.entry.id) {
            let anteil = Double(s.bytes) / Double(vorher.bytes)
            if anteil < 0.5 || anteil > 2.0 {
                throw Unplausibel(grund: "Grösse \(s.bytes) Bytes statt \(vorher.bytes) (\(Int(anteil * 100)) %), ausserhalb von 50 bis 200 %")
            }
        }
    }

    func pruefeKopf(_ s: LoadedSource) throws {
        guard !s.entry.kopfPflicht.isEmpty, let erste = s.files.first else { return }
        let kopf = String(decoding: erste.data.prefix(8192), as: UTF8.self).split(whereSeparator: { $0 == "\n" || $0 == "\r" }).prefix(60)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        for pflicht in s.entry.kopfPflicht where !kopf.contains(pflicht) {
            throw LadeFehler.lizenzGeaendert(id: s.entry.id, fehlt: pflicht)
        }
    }

    /// Vergleicht die Lizenzdatei des Repos, vom selben Commit wie die Liste, mit dem geprüften Text.
    private func pruefeLizenzDatei(_ l: LizenzDatei, _ entry: SourceEntry, commit: String, session: URLSession) async throws {
        let daten = try await hole(herkunft.raw.appendingPathComponent("\(entry.repo)/\(commit)/\(l.datei)"), session: session)
        let ist = LizenzDatei.pruefsumme(daten)
        if ist != l.sha256 { throw LadeFehler.lizenzDateiGeaendert(id: entry.id, datei: l.datei, sha256: ist) }
    }

    /// Wendet `auswahl` an. Eine geänderte Gliederung macht den Stand unplausibel (es gilt der letzte gute), eine ungeklärte Herkunft bricht ab.
    func ausgewaehlt(_ s: LoadedSource) throws -> LoadedSource {
        guard let a = s.entry.auswahl else { return s }
        do {
            let (dateien, ergebnis) = try a.anwenden(s.files)
            return LoadedSource(entry: s.entry, files: dateien, commit: s.commit, stand: s.stand, sha256: s.sha256, bytes: s.bytes, status: s.status, auswahl: ergebnis)
        } catch let Auswahl.Fehler.gliederung(text) { throw Unplausibel(grund: text) } catch let Auswahl.Fehler.herkunft(text) {
            throw LadeFehler.herkunftUngeklaert(id: s.entry.id, grund: text)
        }
    }

    // MARK: Zwischenspeicher

    struct GespeicherterStand: Codable, Sendable {
        let commit: String
        let stand: String
        let sha256: String
        let bytes: Int
        let geladenAm: Date
        let dateien: [String]
    }

    private func ordner(_ entry: SourceEntry) -> URL { cacheOrdner.appendingPathComponent(entry.id, isDirectory: true) }

    func leseStand(_ entry: SourceEntry) -> GespeicherterStand? {
        guard let d = try? Data(contentsOf: ordner(entry).appendingPathComponent("stand.json")) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(GespeicherterStand.self, from: d)
    }

    func leseCache(_ entry: SourceEntry, stand: GespeicherterStand) -> [LoadedFile]? {
        var out: [LoadedFile] = []
        for (i, pfad) in stand.dateien.enumerated() {
            guard let d = try? Data(contentsOf: ordner(entry).appendingPathComponent("\(i).txt")) else { return nil }
            out.append(LoadedFile(pfad: pfad, data: d))
        }
        // Gleiche Prüfsumme wie beim Speichern, sonst ist der Zwischenspeicher beschädigt.
        guard let s = try? bauen(entry, out, commit: (stand.commit, stand.stand), status: .frisch), s.sha256 == stand.sha256 else { return nil }
        return out
    }

    func speichere(_ s: LoadedSource) throws {
        let fm = FileManager.default
        let ziel = ordner(s.entry)
        let neu = cacheOrdner.appendingPathComponent(s.entry.id + ".neu", isDirectory: true)
        try? fm.removeItem(at: neu)
        try fm.createDirectory(at: neu, withIntermediateDirectories: true)
        for (i, f) in s.files.enumerated() { try f.data.write(to: neu.appendingPathComponent("\(i).txt")) }
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        let stand = GespeicherterStand(commit: s.commit, stand: s.stand, sha256: s.sha256, bytes: s.bytes, geladenAm: jetzt(), dateien: s.files.map(\.pfad))
        try enc.encode(stand).write(to: neu.appendingPathComponent("stand.json"))
        try? fm.removeItem(at: ziel)
        try fm.moveItem(at: neu, to: ziel)
    }

    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
}

enum LadeFehlerIntern: Error, CustomStringConvertible {
    case netz(String)
    case status(Int, String)

    var description: String {
        switch self {
        case let .netz(s): s
        case let .status(code, pfad): "HTTP \(code) für \(pfad)"
        }
    }
}
