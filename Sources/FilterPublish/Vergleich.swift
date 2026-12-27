import Foundation

/// Ein Fund beim Vergleich mit der letzten Ausgabe. Jeder bricht die Veröffentlichung ab, wenn er nicht von Hand freigegeben ist.
public struct Befund: Equatable, Sendable {
    public enum Art: String, Sendable { case einbruch, zuwachs, ausnahmenEinbruch, teilVerschwunden, versionNichtGroesser }
    public let art: Art
    public let ziel: String
    public let alt: Int
    public let neu: Int
    public var text: String {
        switch art {
        case .einbruch: "\(ziel): \(alt) auf \(neu) Regeln (\(Self.prozent(alt, neu))), mehr als 20 % weniger"
        case .zuwachs: "\(ziel): \(alt) auf \(neu) Regeln (\(Self.prozent(alt, neu))), mehr als 30 % mehr"
        case .ausnahmenEinbruch: "\(ziel): Ausnahmen \(alt) auf \(neu) (\(Self.prozent(alt, neu))), mehr als 20 % weniger"
        case .teilVerschwunden: "\(ziel): war mit \(alt) Regeln da, fehlt jetzt"
        case .versionNichtGroesser: "Version \(neu) nicht grösser als \(alt)"
        }
    }

    static func prozent(_ alt: Int, _ neu: Int) -> String {
        alt == 0 ? "neu" : String(format: "%+.1f %%", (Double(neu) / Double(alt) - 1) * 100)
    }
}

/// Der Vergleich mit der letzten Ausgabe. Ein Teil unter 100 Regeln im alten Stand wird nur auf Verschwinden geprüft: Bei so
/// wenigen Regeln sagt eine Prozentzahl nichts.
public enum Vergleich {
    public static let mindestRegeln = 100

    public enum Ergebnis: Equatable, Sendable {
        /// Nichts hat sich geändert, nichts zu veröffentlichen.
        case unveraendert
        case geaendert(befunde: [Befund])
    }

    /// `freigaben`: Teil oder Extension mit der erwarteten Zahl der Regeln. Stimmt die neue Zahl genau, gilt der Fund als freigegeben.
    public static func vergleiche(neu: Manifest, alt: Manifest?, freigaben: [String: Int] = [:]) -> Ergebnis {
        guard let alt else { return .geaendert(befunde: []) }
        var befunde: [Befund] = []
        if neu.version <= alt.version { befunde.append(Befund(art: .versionNichtGroesser, ziel: "manifest", alt: alt.version, neu: neu.version)) }

        func pruefeZahl(_ ziel: String, _ a: Int, _ n: Int) {
            guard a >= mindestRegeln else { return }
            if freigaben[ziel] == n { return }
            // Ganzzahlig gerechnet: Genau 20 % weniger und genau 30 % mehr sind noch erlaubt.
            if n * 100 < a * 80 { befunde.append(Befund(art: .einbruch, ziel: ziel, alt: a, neu: n)) }
            if n * 100 > a * 130 { befunde.append(Befund(art: .zuwachs, ziel: ziel, alt: a, neu: n)) }
        }

        let neuTeile = Dictionary(uniqueKeysWithValues: neu.teile.map { ($0.id, $0) })
        for a in alt.teile {
            guard let n = neuTeile[a.id] else {
                if freigaben[a.id] != 0 { befunde.append(Befund(art: .teilVerschwunden, ziel: a.id, alt: a.regeln, neu: 0)) }
                continue
            }
            pruefeZahl(a.id, a.regeln, n.regeln)
            if a.ausnahmen >= 20, n.ausnahmen * 100 < a.ausnahmen * 80, freigaben[a.id + "/ausnahmen"] != n.ausnahmen {
                befunde.append(Befund(art: .ausnahmenEinbruch, ziel: a.id, alt: a.ausnahmen, neu: n.ausnahmen))
            }
        }
        let neuSummen = Dictionary(uniqueKeysWithValues: neu.summen.map { ($0.extension, $0) })
        for a in alt.summen {
            guard let n = neuSummen[a.extension] else {
                if freigaben[a.extension] != 0 { befunde.append(Befund(art: .teilVerschwunden, ziel: a.extension, alt: a.regelnMax, neu: 0)) }
                continue
            }
            pruefeZahl(a.extension, a.regelnMax, n.regelnMax)
        }

        let gleich = neu.teile.count == alt.teile.count && neu.teile.allSatisfy { t in alt.teile.first { $0.id == t.id }?.sha256 == t.sha256 }
            && neu.quellen.map(\.commit) == alt.quellen.map(\.commit)
        if gleich, befunde.isEmpty { return .unveraendert }
        return .geaendert(befunde: befunde)
    }
}
