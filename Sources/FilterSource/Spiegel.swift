import CryptoKit
import FilterModel
import Foundation

/// Bedient `quellen.json` aus Dateien auf der Platte, wie GitHub es täte: Commit eines Zweigs und Rohdateien. Für `--lokal` und
/// die Tests. Der Commit ist aus dem Inhalt abgeleitet, ändert sich also, wenn sich eine Datei ändert.
public final class LokalerSpiegel: @unchecked Sendable {
    /// Eine eingebaute Störung, um die Abwehr zu prüfen.
    public enum Stoerung: Sendable {
        /// Eine HTML-Seite statt der Liste.
        case html
        /// Der Kopf kündigt mehr an, als kommt: Verbindung bricht ab.
        case abgeschnitten
        /// Eine Antwort mit diesem Status.
        case status(Int)
        /// Antwort nach dieser Wartezeit.
        case langsam(Duration)
        /// Dieser Inhalt statt der Datei.
        case inhalt(String)
        /// Nur die ersten zwei Fünftel der Datei, vollständig gesendet (kein Netzfehler, nur eine halbe Liste).
        case haelfte
    }

    private let lock = NSLock()
    private var server: LokalerServer?
    private var dateien: [String: Data] = [:]
    private var commits: [String: String] = [:]
    private var stoerungen: [(teil: String, art: Stoerung)] = []
    private let datum: String

    public var herkunft: Herkunft { .lokal(port: server?.port ?? 0) }
    public var anfragen: [HTTPAnfrage] { server?.anfragen ?? [] }

    /// `listen`: Ordner, in dem je Quelle ein Unterordner mit den Dateien liegt (`spiegel` oder die Kennung).
    public init(registry: SourceRegistry, listen: URL, commitDatum: String = "2026-12-27T01:02:03Z") throws {
        datum = commitDatum
        var je: [String: [(String, Data)]] = [:]
        for q in registry.quellen where !q.eigen {
            if q.adresse != nil {
                // Quelle ohne Repo: liegt unter /direkt/<Kennung>/<Datei>
                for g in q.gruppen {
                    let ort = listen.appendingPathComponent(g.spiegel ?? q.id, isDirectory: true)
                    for d in g.dateien {
                        if let data = try? Data(contentsOf: ort.appendingPathComponent(d)) { dateien["direkt/" + q.id + "/" + g.pfad(d)] = data }
                    }
                }
                continue
            }
            // Die Lizenzdatei liegt neben den Listen, unter ihrem Namen ohne Ordner. Sie zählt nicht zum Commit der Liste.
            if let l = q.lizenzDatei?.datei, let data = try? Data(contentsOf: listen.appendingPathComponent("\(q.id)/\((l as NSString).lastPathComponent)")) {
                dateien[q.repo + "/" + l] = data
            }
            for g in q.gruppen {
                let ort = listen.appendingPathComponent(g.spiegel ?? q.id, isDirectory: true)
                for d in g.dateien {
                    guard let data = try? Data(contentsOf: ort.appendingPathComponent(d)) else { continue }
                    dateien[q.repo + "/" + g.pfad(d)] = data
                    je[q.repo, default: []].append((g.pfad(d), data))
                }
            }
        }
        for (repo, liste) in je {
            var h = SHA256()
            for (pfad, data) in liste.sorted(by: { $0.0 < $1.0 }) {
                h.update(data: Data(pfad.utf8))
                h.update(data: Data(SHA256.hash(data: data)))
            }
            commits[repo] = SourceLoader.hex(h.finalize()).prefix(40).description
        }
        let zweige = Dictionary(registry.quellen.map { ($0.repo, $0.zweig) }, uniquingKeysWith: { a, _ in a })
        server = try LokalerServer { [weak self] _, pfad in self?.antworte(pfad, zweige: zweige) }
    }

    deinit { server?.stop() }

    public func stop() { server?.stop() }

    /// Gilt für jede Anfrage, deren Pfad `teil` enthält (mit `^` davor: damit beginnt). Leer: jede Anfrage. Die letzte passende Störung zählt.
    public func stoere(_ teil: String, _ art: Stoerung) {
        lock.lock(); stoerungen.append((teil, art)); lock.unlock()
    }

    public func entstoere() {
        lock.lock(); stoerungen.removeAll(); lock.unlock()
    }

    /// Ändert den Inhalt einer Datei (neuer Commit). `pfad` ist `<repo>/<pfad im Repo>`.
    public func setze(_ pfad: String, _ data: Data) {
        lock.lock()
        dateien[pfad] = data
        let repo = commits.keys.filter { pfad.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        if let repo {
            var h = SHA256()
            for (p, d) in dateien.filter({ $0.key.hasPrefix(repo + "/") }).sorted(by: { $0.key < $1.key }) {
                h.update(data: Data(p.utf8))
                h.update(data: Data(SHA256.hash(data: d)))
            }
            commits[repo] = SourceLoader.hex(h.finalize()).prefix(40).description
        }
        lock.unlock()
    }

    public func commit(von repo: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        return commits[repo]
    }

    private func antworte(_ pfad: String, zweige: [String: String]) -> HTTPAntwort? {
        lock.lock()
        let art = stoerungen.last { $0.teil.isEmpty || ($0.teil.hasPrefix("^") ? pfad.hasPrefix(String($0.teil.dropFirst())) : pfad.contains($0.teil)) }?.art
        lock.unlock()
        if let art, case let .status(code) = art { return HTTPAntwort(status: code, body: Data("Fehler".utf8)) }
        if let art, case let .langsam(d) = art { return normal(pfad, zweige: zweige, verzoegerung: d) }
        if let art, case .html = art { return HTTPAntwort(typ: "text/html", body: Data("<!DOCTYPE html><html><head><title>Wartung</title></head><body>Bitte warten</body></html>".utf8)) }
        if let art, case let .inhalt(s) = art { return HTTPAntwort(body: Data(s.utf8)) }
        guard var antwort = normal(pfad, zweige: zweige, verzoegerung: nil) else { return nil }
        if let art, antwort.status == 200, !pfad.hasPrefix("/repos/") {
            switch art {
            case .abgeschnitten:
                antwort.angekuendigteLaenge = antwort.body.count
                antwort.body = antwort.body.prefix(antwort.body.count / 2)
            case .haelfte:
                antwort.body = antwort.body.prefix(antwort.body.count * 2 / 5)
            default: break
            }
        }
        return antwort
    }

    private func normal(_ pfad: String, zweige: [String: String], verzoegerung: Duration?) -> HTTPAntwort? {
        lock.lock(); defer { lock.unlock() }
        let teile = pfad.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if teile.count >= 5, teile[0] == "repos", teile[3] == "commits" {
            let repo = teile[1] + "/" + teile[2]
            guard let sha = commits[repo], zweige[repo] == teile[4] else { return nil }
            let json = #"{"sha":"\#(sha)","commit":{"committer":{"date":"\#(datum)"}}}"#
            return HTTPAntwort(typ: "application/json", body: Data(json.utf8), verzoegerung: verzoegerung)
        }
        if teile.count >= 3, teile[0] == "direkt" {
            guard let data = dateien[teile.joined(separator: "/")] else { return nil }
            return HTTPAntwort(body: data, verzoegerung: verzoegerung)
        }
        // /<owner>/<name>/<commit>/<pfad>
        guard teile.count >= 4 else { return nil }
        let repo = teile[0] + "/" + teile[1]
        guard commits[repo] == teile[2], let data = dateien[repo + "/" + teile[3...].joined(separator: "/")] else { return nil }
        return HTTPAntwort(body: data, verzoegerung: verzoegerung)
    }
}
