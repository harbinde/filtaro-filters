import Foundation
import SafariRules

/// Eine gepflegte Liste von Hosts neben `quellen.json`: je Zeile ein Host, ein `#` und der Grund. Zeilen mit `!` sind Kommentare.
/// Jeder Fehler darin ist ein Fehler im eigenen Repo und bricht den Lauf ab.
public struct HostListe: Sendable {
    /// Host (klein, ASCII) und Grund, in der Reihenfolge der Datei.
    public let eintraege: [(host: String, grund: String)]
    public var hosts: Set<String> { Set(eintraege.map(\.host)) }

    public init(text: String) throws {
        var out: [(host: String, grund: String)] = []
        var gesehen: Set<String> = []
        for (i, zeile) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
            let z = zeile.trimmingCharacters(in: .whitespaces)
            if z.isEmpty || z.hasPrefix("!") { continue }
            let teile = z.split(separator: "#", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard teile.count == 2, !teile[1].isEmpty else { throw QuellenFehler.hostliste(zeile: i + 1, "kein Grund: \(z)") }
            guard let d = try? Domain(teile[0]), d.host == teile[0], d.host.contains(".") else {
                throw QuellenFehler.hostliste(zeile: i + 1, "kein Host: \(teile[0])")
            }
            guard gesehen.insert(d.host).inserted else { throw QuellenFehler.hostliste(zeile: i + 1, "\(d.host) doppelt") }
            out.append((d.host, teile[1]))
        }
        guard !out.isEmpty else { throw QuellenFehler.hostliste(zeile: 0, "leer") }
        eintraege = out
    }

    public static func lade(_ pfad: String, ordner: URL?) throws -> HostListe {
        guard let ordner, let daten = try? Data(contentsOf: ordner.appendingPathComponent(pfad)) else { throw QuellenFehler.ungueltig("\(pfad) fehlt") }
        return try HostListe(text: String(decoding: daten, as: UTF8.self))
    }
}
