import Foundation

/// Das Manifest einer Ausgabe. `manifest.sig` daneben unterschreibt genau diese Bytes.
public struct Manifest: Codable, Equatable, Sendable {
    public var format: Int
    /// Steigt immer. Die App nimmt nie eine kleinere an.
    public var version: Int
    /// ISO 8601, UTC.
    public var erzeugt: String
    public var gueltigAbApp: String
    public var schluessel: String
    public var teile: [Teil]
    public var summen: [Summe]
    public var quellen: [Quelle]

    public struct Teil: Codable, Equatable, Sendable {
        public var id: String
        public var quelle: String
        public var `extension`: String
        public var kategorie: String
        public var sprache: String?
        /// Der Teil enthält nur Ausnahmen, die die Quelle aus ihrer Heimat mitliefert. Aktiv, wenn die Kategorie der Quelle aktiv ist.
        public var nurAusnahmen: Bool
        public var url: String
        public var sha256: String
        public var bytes: Int
        public var sha256Gepackt: String
        public var bytesGepackt: Int
        public var regeln: Int
        public var regelnAllesMitBedingung: Int
        /// Zeilen der Quelle, die nicht umgesetzt wurden. Nur beim Teil in der Heimat der Quelle, sonst 0.
        public var nichtUnterstuetzt: Int
        /// Regeln in `networkExceptions` (für den Vergleich mit dem Vortag).
        public var ausnahmen: Int

        public init(
            id: String, quelle: String, extension: String, kategorie: String, sprache: String?, nurAusnahmen: Bool, url: String, sha256: String,
            bytes: Int, sha256Gepackt: String, bytesGepackt: Int, regeln: Int, regelnAllesMitBedingung: Int, nichtUnterstuetzt: Int, ausnahmen: Int
        ) {
            self.id = id; self.quelle = quelle; self.extension = `extension`; self.kategorie = kategorie; self.sprache = sprache
            self.nurAusnahmen = nurAusnahmen; self.url = url; self.sha256 = sha256; self.bytes = bytes; self.sha256Gepackt = sha256Gepackt
            self.bytesGepackt = bytesGepackt; self.regeln = regeln; self.regelnAllesMitBedingung = regelnAllesMitBedingung
            self.nichtUnterstuetzt = nichtUnterstuetzt; self.ausnahmen = ausnahmen
        }
    }

    public struct Summe: Codable, Equatable, Sendable {
        /// `ads`, `ads-2`, …
        public var `extension`: String
        public var regelnMax: Int
        public var regelnAllesMitBedingungMax: Int
        public var bytesMax: Int

        public init(extension: String, regelnMax: Int, regelnAllesMitBedingungMax: Int, bytesMax: Int) {
            self.extension = `extension`; self.regelnMax = regelnMax
            self.regelnAllesMitBedingungMax = regelnAllesMitBedingungMax; self.bytesMax = bytesMax
        }
    }

    public struct Quelle: Codable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var kategorie: String
        public var sprache: String?
        public var stand: String
        public var commit: String
        public var lizenz: String
        public var lizenzUrl: String
        public var autoren: String
        public var sha256: String

        public init(id: String, name: String, kategorie: String, sprache: String?, stand: String, commit: String, lizenz: String,
                    lizenzUrl: String, autoren: String, sha256: String) {
            self.id = id; self.name = name; self.kategorie = kategorie; self.sprache = sprache; self.stand = stand; self.commit = commit
            self.lizenz = lizenz; self.lizenzUrl = lizenzUrl; self.autoren = autoren; self.sha256 = sha256
        }
    }

    public init(format: Int, version: Int, erzeugt: String, gueltigAbApp: String, schluessel: String, teile: [Teil], summen: [Summe], quellen: [Quelle]) {
        self.format = format; self.version = version; self.erzeugt = erzeugt; self.gueltigAbApp = gueltigAbApp
        self.schluessel = schluessel; self.teile = teile; self.summen = summen; self.quellen = quellen
    }

    public func kodiert() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(self)
    }

    public static func lese(_ daten: Data) throws -> Manifest {
        try JSONDecoder().decode(Manifest.self, from: daten)
    }

    /// `JJJJMMTTNN`: Datum und laufende Nummer, immer grösser als `vorher`.
    public static func neueVersion(jetzt: Date, vorher: Int?) -> Int {
        var kal = Calendar(identifier: .gregorian)
        kal.timeZone = TimeZone(identifier: "UTC")!
        let c = kal.dateComponents([.year, .month, .day], from: jetzt)
        let basis = (c.year! * 10_000 + c.month! * 100 + c.day!) * 100 + 1
        if let vorher, vorher >= basis { return vorher + 1 }
        return basis
    }

    public static func zeitstempel(_ d: Date) -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: d)
    }
}
