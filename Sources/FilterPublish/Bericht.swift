import Foundation

/// Der Bericht einer Ausgabe: Zahlen, Gründe, Änderung zum Vortag. Als `bericht.json` und `bericht.md` im Satz.
public struct Bericht: Codable, Sendable, Equatable {
    public var version: Int
    public var erzeugt: String
    public var dauerSekunden: Double
    public var quellen: [QuelleBericht]
    public var dateien: [DateiBericht]
    public var wirkung: WirkungBericht
    /// Zeilen je Grund, über alle Quellen. Schlüssel ist der Code des Grundes.
    public var gruende: [String: Int]
    /// Höchstens 20 Beispiele je Grund.
    public var beispiele: [String: [String]]
    public var schicksale: [String: Int]
    public var notizen: [String: Int]
    public var aenderung: [Aenderung]
    public var meldungen: [String]

    public struct QuelleBericht: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var commit: String
        public var stand: String
        public var lizenz: String
        /// `frisch` oder `zwischenspeicher: <Grund>`.
        public var status: String
        public var zeilen: Int
        public var nichtUnterstuetzt: Int
        public var ungueltigeSelektoren: Int

        public init(id: String, name: String, commit: String, stand: String, lizenz: String, status: String, zeilen: Int,
                    nichtUnterstuetzt: Int, ungueltigeSelektoren: Int) {
            self.id = id; self.name = name; self.commit = commit; self.stand = stand; self.lizenz = lizenz; self.status = status
            self.zeilen = zeilen; self.nichtUnterstuetzt = nichtUnterstuetzt; self.ungueltigeSelektoren = ungueltigeSelektoren
        }
    }

    /// Eine geprüfte Datei (Kombination einer Extension).
    public struct DateiBericht: Codable, Sendable, Equatable {
        public var name: String
        public var kombination: String
        public var regeln: Int
        public var regelnAllesMitBedingung: Int
        public var bytes: Int
        public var kompiliert: String
        public var kompilierSekunden: Double
        public var budgetOk: Bool

        public init(name: String, kombination: String, regeln: Int, regelnAllesMitBedingung: Int, bytes: Int, kompiliert: String,
                    kompilierSekunden: Double, budgetOk: Bool) {
            self.name = name; self.kombination = kombination; self.regeln = regeln; self.regelnAllesMitBedingung = regelnAllesMitBedingung
            self.bytes = bytes; self.kompiliert = kompiliert; self.kompilierSekunden = kompilierSekunden; self.budgetOk = budgetOk
        }
    }

    public struct WirkungBericht: Codable, Sendable, Equatable {
        public var gesamt: Int
        public var bestanden: Int
        public var fehlgeschlagen: [String]

        public init(gesamt: Int, bestanden: Int, fehlgeschlagen: [String]) {
            self.gesamt = gesamt; self.bestanden = bestanden; self.fehlgeschlagen = fehlgeschlagen
        }
    }

    public struct Aenderung: Codable, Sendable, Equatable {
        public var ziel: String
        public var alt: Int?
        public var neu: Int

        public init(ziel: String, alt: Int?, neu: Int) {
            self.ziel = ziel; self.alt = alt; self.neu = neu
        }
    }

    public init(
        version: Int, erzeugt: String, dauerSekunden: Double, quellen: [QuelleBericht], dateien: [DateiBericht], wirkung: WirkungBericht,
        gruende: [String: Int], beispiele: [String: [String]], schicksale: [String: Int], notizen: [String: Int], aenderung: [Aenderung],
        meldungen: [String]
    ) {
        self.version = version; self.erzeugt = erzeugt; self.dauerSekunden = dauerSekunden; self.quellen = quellen; self.dateien = dateien
        self.wirkung = wirkung; self.gruende = gruende; self.beispiele = beispiele; self.schicksale = schicksale; self.notizen = notizen
        self.aenderung = aenderung; self.meldungen = meldungen
    }

    public func json() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try enc.encode(self)
    }

    public func markdown() -> String {
        var m = "# Filterstand \(version)\n\nErzeugt \(erzeugt), Laufzeit \(String(format: "%.1f", dauerSekunden)) s.\n\n"
        if !meldungen.isEmpty { m += "## Meldungen\n\n" + meldungen.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
        m += "## Dateien je Extension\n\n| Datei | Kombination | Regeln | davon `.*` mit Bedingung | Bytes | Kompilieren | Budget |\n|---|---|---|---|---|---|---|\n"
        for d in dateien {
            m += "| \(d.name) | \(d.kombination) | \(d.regeln) | \(d.regelnAllesMitBedingung) | \(d.bytes) | \(d.kompiliert) (\(String(format: "%.1f", d.kompilierSekunden)) s) | \(d.budgetOk ? "ok" : "ÜBERSCHRITTEN") |\n"
        }
        m += "\n## Änderung zum letzten Stand\n\n"
        if aenderung.isEmpty { m += "Kein früherer Stand zum Vergleich.\n" } else {
            m += "| Teil oder Extension | vorher | jetzt | Änderung |\n|---|---|---|---|\n"
            for a in aenderung {
                let diff = a.alt.map { String(format: "%+d", a.neu - $0) } ?? "neu"
                m += "| \(a.ziel) | \(a.alt.map(String.init) ?? "-") | \(a.neu) | \(diff) |\n"
            }
        }
        m += "\n## Quellen\n\n| Quelle | Commit | Stand | Lizenz | Zeilen | nicht umgesetzt | ungültige Selektoren | Status |\n|---|---|---|---|---|---|---|---|\n"
        for q in quellen {
            m += "| \(q.name) (`\(q.id)`) | `\(q.commit.prefix(10))` | \(q.stand) | \(q.lizenz) | \(q.zeilen) | \(q.nichtUnterstuetzt) | \(q.ungueltigeSelektoren) | \(q.status) |\n"
        }
        m += "\n## Schicksal der Zeilen\n\n" + schicksale.sorted { $0.key < $1.key }.map { "- \($0.key): \($0.value)" }.joined(separator: "\n") + "\n"
        m += "\n## Gründe, warum Zeilen nicht umgesetzt wurden\n\n"
        for (grund, n) in gruende.sorted(by: { ($1.value, $0.key) < ($0.value, $1.key) }) {
            m += "- `\(grund)`: \(n)\n"
        }
        if !notizen.isEmpty {
            m += "\n## Vorgänge\n\n" + notizen.sorted { $0.key < $1.key }.map { "- \($0.key): \($0.value)" }.joined(separator: "\n") + "\n"
        }
        m += "\n## Wirkungsfälle\n\n\(wirkung.bestanden) von \(wirkung.gesamt) bestanden."
        if !wirkung.fehlgeschlagen.isEmpty { m += " Fehlgeschlagen: " + wirkung.fehlgeschlagen.joined(separator: ", ") + "." }
        m += "\n"
        return m
    }
}
