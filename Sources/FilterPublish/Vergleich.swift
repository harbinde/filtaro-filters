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
///
/// Zwei Dinge sind gewöhnlich und kein Fund: Eine neue Quelle lässt die Summe einer Extension springen (gezählt wird die Summe ohne sie), und
/// eine kleine Kopie von Ausnahmen einer Sprachliste verschwindet, wenn die Liste ihre letzte Ausnahme für diese Extension streicht.
public enum Vergleich {
    public static let mindestRegeln = 100
    /// Bis zu so vielen Regeln darf ein Teil, der nur Ausnahmen einer Sprachliste enthält, ohne Freigabe verschwinden.
    public static let kleineAusnahmen = 20

    public enum Ergebnis: Equatable, Sendable {
        /// Nichts hat sich geändert, nichts zu veröffentlichen.
        case unveraendert
        case geaendert(befunde: [Befund])
    }

    /// Regeln und Ausnahmen eines Teils.
    public struct Zahlen: Equatable, Sendable {
        public let regeln: Int
        public let ausnahmen: Int
        public init(regeln: Int, ausnahmen: Int) {
            self.regeln = regeln
            self.ausnahmen = ausnahmen
        }
    }

    private static func zahl(_ ziel: String, _ a: Int, _ n: Int, _ freigaben: [String: Int]) -> [Befund] {
        guard a >= mindestRegeln, freigaben[ziel] != n else { return [] }
        // Ganzzahlig gerechnet: Genau 20 % weniger und genau 30 % mehr sind noch erlaubt.
        if n * 100 < a * 80 { return [Befund(art: .einbruch, ziel: ziel, alt: a, neu: n)] }
        if n * 100 > a * 130 { return [Befund(art: .zuwachs, ziel: ziel, alt: a, neu: n)] }
        return []
    }

    /// Die Teile einzeln, ohne die Summen je Extension. Jeder Fund gehört genau einer Quelle: So lässt sich eine Sprachliste prüfen, bevor etwas gebaut ist.
    public static func teile(neu: [String: Zahlen], alt: [Manifest.Teil], freigaben: [String: Int] = [:]) -> [Befund] {
        var befunde: [Befund] = []
        for a in alt {
            guard let n = neu[a.id] else {
                if a.nurAusnahmen, a.sprache != nil, a.regeln <= kleineAusnahmen { continue }
                if freigaben[a.id] != 0 { befunde.append(Befund(art: .teilVerschwunden, ziel: a.id, alt: a.regeln, neu: 0)) }
                continue
            }
            befunde += zahl(a.id, a.regeln, n.regeln, freigaben)
            if a.ausnahmen >= 20, n.ausnahmen * 100 < a.ausnahmen * 80, freigaben[a.id + "/ausnahmen"] != n.ausnahmen {
                befunde.append(Befund(art: .ausnahmenEinbruch, ziel: a.id, alt: a.ausnahmen, neu: n.ausnahmen))
            }
        }
        return befunde
    }

    /// `freigaben`: Teil oder Extension mit der erwarteten Zahl der Regeln. Stimmt die neue Zahl genau, gilt der Fund als freigegeben.
    ///
    /// Nennt `neu.hinweise` eine Quelle ohne Regeln aus einem früheren Stand, fehlt sie mit Ansage: Ihre Teile sind kein Fund, und die Summen zählen ohne sie.
    public static func vergleiche(neu: Manifest, alt: Manifest?, freigaben: [String: Int] = [:]) -> Ergebnis {
        guard let alt else { return .geaendert(befunde: []) }
        var befunde: [Befund] = []
        if neu.version <= alt.version { befunde.append(Befund(art: .versionNichtGroesser, ziel: "manifest", alt: alt.version, neu: neu.version)) }

        let da = Set(neu.teile.map(\.quelle)), fehlend = Set((neu.hinweise ?? []).map(\.quelle)).subtracting(da)
        befunde += teile(neu: Dictionary(uniqueKeysWithValues: neu.teile.map { ($0.id, Zahlen(regeln: $0.regeln, ausnahmen: $0.ausnahmen)) }),
                         alt: alt.teile.filter { !fehlend.contains($0.quelle) }, freigaben: freigaben)
        let bekannt = Set(alt.quellen.map(\.id))
        var neueQuellen: [String: Int] = [:], ohne: [String: Int] = [:]
        for t in neu.teile where !bekannt.contains(t.quelle) { neueQuellen[t.extension, default: 0] += t.regeln }
        for t in alt.teile where fehlend.contains(t.quelle) { ohne[t.extension, default: 0] += t.regeln }
        let neuSummen = Dictionary(uniqueKeysWithValues: neu.summen.map { ($0.extension, $0) })
        for a in alt.summen {
            guard let n = neuSummen[a.extension] else {
                if freigaben[a.extension] != 0 { befunde.append(Befund(art: .teilVerschwunden, ziel: a.extension, alt: a.regelnMax, neu: 0)) }
                continue
            }
            if freigaben[a.extension] == n.regelnMax { continue }
            befunde += zahl(a.extension, a.regelnMax - ohne[a.extension, default: 0], n.regelnMax - neueQuellen[a.extension, default: 0], freigaben)
        }

        let gleich = neu.teile.count == alt.teile.count && neu.teile.allSatisfy { t in alt.teile.first { $0.id == t.id }?.sha256 == t.sha256 }
            && neu.quellen.map(\.commit) == alt.quellen.map(\.commit) && hinweise(neu) == hinweise(alt)
        if gleich, befunde.isEmpty { return .unveraendert }
        return .geaendert(befunde: befunde)
    }

    /// Was die Hinweise sagen, ohne den Wortlaut: Eine andere Fehlernummer desselben Servers ist keine Neuigkeit.
    private static func hinweise(_ m: Manifest) -> [String] { (m.hinweise ?? []).map { "\($0.quelle) \($0.art)" } }
}
