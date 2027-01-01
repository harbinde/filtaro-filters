import CryptoKit
import FilterConvert
import FilterModel
import FilterVerify
import Foundation
import SafariRules

/// Eine Datei des Satzes.
public struct AusgabeDatei: Sendable {
    public let name: String
    public let roh: Data
    public let gepackt: Data
    public let sha256: String
}

/// Der fertige Satz im Speicher: Teile, Manifest, Unterschrift. Noch nichts auf der Platte.
public struct Satz: Sendable {
    public let manifest: Manifest
    public let manifestBytes: Data
    public let signatur: String
    public let dateien: [AusgabeDatei]
    public var bytesRoh: Int { dateien.reduce(0) { $0 + $1.roh.count } }
    public var bytesGepackt: Int { dateien.reduce(0) { $0 + $1.gepackt.count } }
}

/// Angaben zu einem Teil, die nicht im Teil selbst stehen.
public struct TeilAngaben: Sendable {
    public let kategorie: String
    public let sprache: String?
    /// Zeilen der Quelle, die nicht umgesetzt wurden. Der Teil in der Heimat der Quelle trägt sie, die übrigen 0.
    public let nichtUnterstuetzt: Int
    public let heimat: ContentBlockerExtension?
    public init(kategorie: String, sprache: String?, nichtUnterstuetzt: Int, heimat: ContentBlockerExtension? = nil) {
        self.kategorie = kategorie
        self.sprache = sprache
        self.nichtUnterstuetzt = nichtUnterstuetzt
        self.heimat = heimat
    }
}

/// Baut aus den Teilen den signierten Satz und schreibt ihn.
public enum Ausgeber {
    public struct Eingabe: Sendable {
        public var teile: [RulePart]
        public var angaben: [SourceID: TeilAngaben]
        public var quellen: [Manifest.Quelle]
        public var summen: [Manifest.Summe]
        public var basisURL: String
        public var version: Int
        public var jetzt: Date
        public var gueltigAbApp: String
        public var hinweise: [Manifest.Hinweis] = []

        public init(teile: [RulePart], angaben: [SourceID: TeilAngaben], quellen: [Manifest.Quelle], summen: [Manifest.Summe],
                    basisURL: String, version: Int, jetzt: Date, gueltigAbApp: String = "1.0") {
            self.teile = teile
            self.angaben = angaben
            self.quellen = quellen
            self.summen = summen
            self.basisURL = basisURL
            self.version = version
            self.jetzt = jetzt
            self.gueltigAbApp = gueltigAbApp
        }
    }

    public static func baue(_ eingabe: Eingabe, signierer: Signierer) throws -> Satz {
        var dateien: [AusgabeDatei] = []
        var teile: [Manifest.Teil] = []
        let basis = eingabe.basisURL.hasSuffix("/") ? eingabe.basisURL : eingabe.basisURL + "/"
        for t in eingabe.teile.sorted(by: { $0.id < $1.id }) {
            let roh = try PartFile.data(t)
            let gepackt = try Verpackung.packe(roh)
            let sha = Verpackung.sha256(roh)
            dateien.append(AusgabeDatei(name: sha + ".ftr.z", roh: roh, gepackt: gepackt, sha256: sha))
            let g = t.groups
            let anzahl = t.regelZahl
            var ohneAbschluss = g
            ohneAbschluss.documentClosingRule = false
            let bedingung = anzahl == 0 ? 0 : try RuleBuilder(
                blocker: t.blocker, budget: RuleBudget(totalRules: .max, maxMatchAllConditionalRules: .max, maxBytes: nil)
            ).build(ohneAbschluss).matchAllConditionalRuleCount
            let a = eingabe.angaben[t.source] ?? TeilAngaben(kategorie: t.blocker.id, sprache: nil, nichtUnterstuetzt: 0)
            teile.append(Manifest.Teil(
                id: t.id.rawValue, quelle: t.source.rawValue, extension: Zusammensetzer.name(von: t.id), kategorie: a.kategorie,
                sprache: a.sprache, nurAusnahmen: t.isExceptionCopy, url: basis + sha + ".ftr.z", sha256: sha, bytes: roh.count,
                sha256Gepackt: Verpackung.sha256(gepackt), bytesGepackt: gepackt.count, regeln: anzahl, regelnAllesMitBedingung: bedingung,
                nichtUnterstuetzt: !t.isExceptionCopy && t.blocker == (a.heimat ?? t.blocker) ? a.nichtUnterstuetzt : 0, ausnahmen: g.networkExceptions.count))
        }
        let manifest = Manifest(
            format: 1, version: eingabe.version, erzeugt: Manifest.zeitstempel(eingabe.jetzt), gueltigAbApp: eingabe.gueltigAbApp,
            schluessel: signierer.kennung, teile: teile, summen: eingabe.summen, quellen: eingabe.quellen,
            hinweise: eingabe.hinweise.isEmpty ? nil : eingabe.hinweise)
        let bytes = try manifest.kodiert()
        return Satz(manifest: manifest, manifestBytes: bytes, signatur: try signierer.signiere(bytes), dateien: dateien)
    }

    /// Schreibt den Satz in einen Nachbarordner und tauscht ihn erst dann gegen `ordner` aus, wenn alles geschrieben und `vorTausch` (die Nachprüfung) durch ist: zuerst
    /// die Teile, zuletzt Manifest und Unterschrift. Bei einem Fehler bleibt der alte Stand unberührt.
    public static func schreibe(
        _ satz: Satz, bericht: Bericht, nichtUnterstuetzt: Data, nach ordner: URL, roh: Bool = false,
        vorTausch: (URL) throws -> Void = { _ in }
    ) throws {
        let fm = FileManager.default
        let neu = ordner.deletingLastPathComponent().appendingPathComponent(ordner.lastPathComponent + ".neu", isDirectory: true)
        try? fm.removeItem(at: neu)
        try fm.createDirectory(at: neu, withIntermediateDirectories: true)
        for d in satz.dateien { try d.gepackt.write(to: neu.appendingPathComponent(d.name)) }
        if roh {
            let rohOrdner = neu.appendingPathComponent("roh", isDirectory: true)
            try fm.createDirectory(at: rohOrdner, withIntermediateDirectories: true)
            for d in satz.dateien { try d.roh.write(to: rohOrdner.appendingPathComponent(String(d.name.dropLast(2)))) }
        }
        try bericht.json().write(to: neu.appendingPathComponent("bericht.json"))
        try Data(bericht.markdown().utf8).write(to: neu.appendingPathComponent("bericht.md"))
        try nichtUnterstuetzt.write(to: neu.appendingPathComponent("nicht-unterstuetzt.txt"))
        try Data(Notice.text(satz.manifest).utf8).write(to: neu.appendingPathComponent("NOTICE.txt"))
        try satz.manifestBytes.write(to: neu.appendingPathComponent("manifest.json"))
        try Data(satz.signatur.utf8).write(to: neu.appendingPathComponent("manifest.sig"))
        do { try vorTausch(neu) } catch {
            try? fm.removeItem(at: neu)
            throw error
        }
        try? fm.removeItem(at: ordner)
        try fm.moveItem(at: neu, to: ordner)
    }
}

extension Zusammensetzer {
    /// Name der Datei, in die ein Teil gehört: `ads` oder `ads-2`.
    static func name(von id: PartID) -> String {
        guard let (b, n) = ziel(von: id) else { return "?" }
        return n == 1 ? b.id : "\(b.id)-\(n)"
    }
}

/// Prüft eine geschriebene Ausgabe so, wie die App es täte: Unterschrift über die rohen Bytes, Format und Version, SHA-256 der
/// gepackten Datei, Entpacken mit Obergrenze, SHA-256 der rohen Datei, Kopfzeile und Länge jeder Gruppe.
public enum Nachpruefung {
    public struct Zusammenfassung: Sendable, Equatable {
        public let version: Int
        public let teile: Int
        public let regeln: Int
        public let bytesRoh: Int
        public let bytesGepackt: Int
    }

    /// Grenzen, die jede ausgelieferte Fassung der App fest eingebaut hat (`FilterManifest.Limits`). Ein Manifest darüber lehnt sie **ganz** ab und bleibt
    /// auf ihrem alten Stand. Jede Quelle bringt bis zu sechs Teile mit, viele Sprachen kommen also in ihre Nähe.
    public static let hoechstensTeile = 200
    public static let hoechstensManifest = 1 << 20
    public static let hoechstensGesamt = 256 << 20

    public static func pruefe(ordner: URL, oeffentlich: String, hoechstensJeTeil: Int = 64 << 20, mindestVersion: Int = 0, teileGrenze: Int = hoechstensTeile) throws -> Zusammenfassung {
        func fehler(_ s: String) -> PublishFehler { .nachpruefung(s) }
        let manifestBytes = try Data(contentsOf: ordner.appendingPathComponent("manifest.json"))
        let sig = try String(contentsOf: ordner.appendingPathComponent("manifest.sig"), encoding: .utf8)
        guard Signierer.pruefe(signatur: sig, ueber: manifestBytes, oeffentlich: oeffentlich) else { throw fehler("Unterschrift ungültig") }
        let m = try Manifest.lese(manifestBytes)
        guard m.format == 1 else { throw fehler("Format \(m.format)") }
        guard manifestBytes.count <= hoechstensManifest else { throw fehler("Manifest mit \(manifestBytes.count) Bytes, die App nimmt höchstens \(hoechstensManifest)") }
        guard m.teile.count <= teileGrenze else { throw fehler("\(m.teile.count) Teile, die App nimmt höchstens \(teileGrenze)") }
        guard m.version > mindestVersion else { throw fehler("Version \(m.version) nicht grösser als \(mindestVersion)") }
        var regeln = 0, roh = 0, gepackt = 0
        for t in m.teile {
            let datei = ordner.appendingPathComponent(t.sha256 + ".ftr.z")
            let g = try Data(contentsOf: datei)
            guard g.count == t.bytesGepackt, Verpackung.sha256(g) == t.sha256Gepackt else { throw fehler("\(t.id): Prüfsumme der gepackten Datei") }
            let r = try Verpackung.entpacke(g, hoechstens: hoechstensJeTeil)
            guard r.count == t.bytes, Verpackung.sha256(r) == t.sha256 else { throw fehler("\(t.id): Prüfsumme der entpackten Datei") }
            try pruefeAufbau(r, teil: t)
            regeln += t.regeln; roh += r.count; gepackt += g.count
        }
        guard roh + gepackt <= hoechstensGesamt else { throw fehler("Satz mit \(roh + gepackt) Bytes, die App nimmt höchstens \(hoechstensGesamt)") }
        return Zusammenfassung(version: m.version, teile: m.teile.count, regeln: regeln, bytesRoh: roh, bytesGepackt: gepackt)
    }

    private static func pruefeAufbau(_ roh: Data, teil: Manifest.Teil) throws {
        func fehler(_ s: String) -> PublishFehler { .nachpruefung("\(teil.id): \(s)") }
        let zeilen = roh.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        guard zeilen.count >= 2, zeilen.last?.isEmpty == true,
              let kopf = try? JSONSerialization.jsonObject(with: Data(zeilen[0])) as? [String: Any],
              kopf["format"] as? Int == 1, kopf["teil"] as? String == teil.id,
              let gruppen = kopf["gruppen"] as? [[String: Any]]
        else { throw fehler("Kopfzeile unlesbar") }
        guard gruppen.count == zeilen.count - 2 else { throw fehler("Zahl der Gruppen und Zeilen passt nicht") }
        var summe = 0
        for (i, gruppe) in gruppen.enumerated() {
            let zeile = zeilen[i + 1]
            guard gruppe["bytes"] as? Int == zeile.count else { throw fehler("Länge der Gruppe \(gruppe["name"] ?? "?")") }
            var feld = Data("[".utf8); feld.append(contentsOf: zeile); feld.append(UInt8(ascii: "]"))
            guard let regeln = try? JSONSerialization.jsonObject(with: feld) as? [Any], regeln.count == gruppe["regeln"] as? Int else {
                throw fehler("Regeln der Gruppe \(gruppe["name"] ?? "?") nicht lesbar oder falsch gezählt")
            }
            summe += regeln.count
        }
        guard summe == teil.regeln else { throw fehler("\(summe) Regeln gezählt, \(teil.regeln) im Manifest") }
    }
}
