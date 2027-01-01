import CryptoKit
import Foundation

/// Eine Lizenz, die nicht (nur) im Kopf der Liste steht, sondern in einer Datei des Repos, etwa `LICENSE`. Geladen wird sie vom selben
/// Commit wie die Liste. Ist ihr Text ein anderer als der geprüfte, bricht der Lauf ab wie bei einer geänderten Lizenzzeile.
public struct LizenzDatei: Codable, Sendable, Hashable {
    /// Pfad im Repo.
    public let datei: String
    /// SHA-256 des geprüften Textes nach `normiert`.
    public let sha256: String

    public init(datei: String, sha256: String) {
        self.datei = datei
        self.sha256 = sha256
    }

    /// Leerraum zählt nicht, und eine Jahreszahl darf sich ändern: Ein neues Jahr im Vermerk ändert keine Bedingung.
    static func normiert(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacing(#/\b(?:19|20)[0-9]{2}\b/#, with: "JJJJ")
    }

    static func pruefsumme(_ daten: Data) -> String {
        SourceLoader.hex(SHA256.hash(data: Data(normiert(String(decoding: daten, as: UTF8.self)).utf8)))
    }
}

/// Ein Stück einer Liste zwischen zwei Merkmalen.
public struct Bereich: Codable, Sendable, Hashable {
    /// Text, der in genau einer Kommentarzeile der Quelle vorkommt. Gross und Klein gelten gleich. Mit dieser Zeile beginnt der Bereich.
    public let beginn: String
    /// Text der Zeile, vor der der Bereich endet. `nil`: am Ende der Datei.
    public let ende: String?
    /// Nur Regeln dieser Form gehören dazu (`*` steht für beliebigen Text), die übrigen im Bereich nicht. Für Stücke ohne erkennbares Ende.
    public let form: String?
    /// So viele Zeilen mit Regeln darf der Bereich haben.
    public let mindestens: Int
    public let hoechstens: Int
    /// Der Bereich steht unter einer fremden Lizenz. Fehlt er, bricht der Lauf ab, statt auf den letzten guten Stand auszuweichen: Vielleicht
    /// steht er jetzt ohne sein Merkmal an anderer Stelle.
    public let fremdeLizenz: Bool

    public init(beginn: String, ende: String? = nil, form: String? = nil, mindestens: Int, hoechstens: Int, fremdeLizenz: Bool = false) {
        self.beginn = beginn
        self.ende = ende
        self.form = form
        self.mindestens = mindestens
        self.hoechstens = hoechstens
        self.fremdeLizenz = fremdeLizenz
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        beginn = try c.decode(String.self, forKey: .beginn)
        ende = try c.decodeIfPresent(String.self, forKey: .ende)
        form = try c.decodeIfPresent(String.self, forKey: .form)
        mindestens = try c.decode(Int.self, forKey: .mindestens)
        hoechstens = try c.decode(Int.self, forKey: .hoechstens)
        fremdeLizenz = try c.decodeIfPresent(Bool.self, forKey: .fremdeLizenz) ?? false
    }
}

/// Welcher Teil einer Liste übernommen wird. Drei Gründe führen dazu: Ein Stück steht unter einer Lizenz, die wir nicht nutzen dürfen, ein
/// Abschnitt trifft anderes als Werbung, oder einzelne Regeln schaden. Die übrigen Zeilen behalten ihre Nummer, weggelassene werden leer.
public struct Auswahl: Codable, Sendable, Hashable {
    /// Nur diese Bereiche. Leer: die ganze Liste.
    public let behalten: [Bereich]
    /// Diese Bereiche nicht.
    public let entfernen: [Bereich]
    /// Regeln unter einem Kommentar mit einem dieser Wörter, bis zum nächsten Kommentar oder zur nächsten Leerzeile. Für Regeln, bei denen die
    /// Liste auf eine fremde Quelle verweist.
    public let entfernenNachHinweis: [String]
    /// Einzelne Regeln, ganze Zeile. `*` steht für beliebigen Text.
    public let entfernenZeilen: [String]
    /// Kommentare, in denen ein Herkunftswort (`Auswahl.herkunft`) steht und die geprüft sind. Jeder andere bricht den Lauf ab.
    public let herkunftGeprueft: [String]
    /// Sprachlisten: Nur Regeln, die Werbung treffen. Was wegfällt, steht in `NurWerbung` (FilterPipeline).
    public let nurWerbung: Bool
    /// Wörter für Werbung in der Sprache der Liste, zusätzlich zu den gemeinsamen.
    public let werbewoerter: [String]

    public init(
        behalten: [Bereich] = [], entfernen: [Bereich] = [], entfernenNachHinweis: [String] = [], entfernenZeilen: [String] = [],
        herkunftGeprueft: [String] = [], nurWerbung: Bool = false, werbewoerter: [String] = []
    ) {
        self.behalten = behalten
        self.entfernen = entfernen
        self.entfernenNachHinweis = entfernenNachHinweis
        self.entfernenZeilen = entfernenZeilen
        self.herkunftGeprueft = herkunftGeprueft
        self.nurWerbung = nurWerbung
        self.werbewoerter = werbewoerter
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        behalten = try c.decodeIfPresent([Bereich].self, forKey: .behalten) ?? []
        entfernen = try c.decodeIfPresent([Bereich].self, forKey: .entfernen) ?? []
        entfernenNachHinweis = try c.decodeIfPresent([String].self, forKey: .entfernenNachHinweis) ?? []
        entfernenZeilen = try c.decodeIfPresent([String].self, forKey: .entfernenZeilen) ?? []
        herkunftGeprueft = try c.decodeIfPresent([String].self, forKey: .herkunftGeprueft) ?? []
        nurWerbung = try c.decodeIfPresent(Bool.self, forKey: .nurWerbung) ?? false
        werbewoerter = try c.decodeIfPresent([String].self, forKey: .werbewoerter) ?? []
    }

    /// Was in Kommentaren von Filterlisten auf entlehnte Regeln hinweist.
    static let herkunft = [
        "borrow", "copied from", "copied over", "taken from", "minor modification", "licenced as", "licensed as", "licenced under", "licensed under",
        "also present in", "all rights reserved", "non-commercial", "noncommercial", "by-nc",
    ]

    /// Das Herkunftswort in einem klein geschriebenen Kommentar. «gpl» zählt nur als eigenes Wort (`GPL-3.0`, `GPLv3`), nicht in `boligpluss`.
    static func herkunftswort(_ kommentar: String) -> String? {
        if let w = herkunft.first(where: kommentar.contains) { return w }
        return kommentar.firstMatch(of: #/(?:^|[^a-z])[al]?gpl(?:v?[0-9]|[^a-z]|$)/#) != nil ? "gpl" : nil
    }

    /// Was die Auswahl wegliess. `grund` ist stabil, er steht im Bericht.
    public struct Ergebnis: Sendable, Equatable {
        public var ausserhalb = 0
        public var fremdeLizenz = 0
        public var abschnitt = 0
        public var hinweis = 0
        public var einzeln = 0
        /// Einträge in `entfernenZeilen`, die nichts mehr treffen (die Liste hat die Regel selbst gestrichen).
        public var ohneTreffer: [String] = []

        public var gruende: [(grund: String, zeilen: Int)] {
            [("ausserhalb", ausserhalb), ("fremdeLizenz", fremdeLizenz), ("abschnitt", abschnitt), ("hinweis", hinweis), ("einzeln", einzeln)].filter { $0.1 > 0 }
        }
    }

    enum Fehler: Error, Equatable {
        /// Gliederung der Liste geändert: weiter mit dem letzten guten Stand.
        case gliederung(String)
        /// Herkunft einer Regel ungeklärt: Abbruch.
        case herkunft(String)
    }

    static func istAnweisung(_ zeile: String) -> Bool { zeile.hasPrefix("!#") }
    static func istKommentar(_ zeile: String) -> Bool { (zeile.hasPrefix("!") && !istAnweisung(zeile)) || (zeile.hasPrefix("[") && zeile.hasSuffix("]")) }
    static func istRegel(_ zeile: String) -> Bool { !zeile.isEmpty && !zeile.hasPrefix("!") && !istKommentar(zeile) }

    /// `*` trifft beliebig viele Zeichen, alles andere sich selbst.
    static func passt(_ zeile: String, _ muster: String) -> Bool {
        let t = Array(zeile.utf8), m = Array(muster.utf8)
        var i = 0, j = 0, stern = -1, merke = 0
        while i < t.count {
            if j < m.count, m[j] == UInt8(ascii: "*") { stern = j; merke = i; j += 1 } else if j < m.count, m[j] == t[i] { i += 1; j += 1 } else if stern >= 0 {
                j = stern + 1; merke += 1; i = merke
            } else { return false }
        }
        while j < m.count, m[j] == UInt8(ascii: "*") { j += 1 }
        return j == m.count
    }

    func anwenden(_ dateien: [LoadedFile]) throws -> (dateien: [LoadedFile], ergebnis: Ergebnis) {
        var ergebnis = Ergebnis()
        // Der Text ohne Rand entscheidet, geschrieben wird die Zeile unverändert.
        let original = dateien.map { d -> [String] in
            var t = String(decoding: d.data, as: UTF8.self)
            if t.hasPrefix("\u{FEFF}") { t.removeFirst() }
            return t.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        }
        let kern = original.map { $0.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } }
        let klein = kern.map { $0.map { Self.istKommentar($0) || Self.istAnweisung($0) ? $0.lowercased() : "" } }
        // `true`: Die Zeile bleibt.
        var bleibt = kern.map { [Bool](repeating: behalten.isEmpty, count: $0.count) }

        /// Die Zeilen eines Bereichs samt der Zeile, mit der er beginnt.
        func finde(_ b: Bereich) throws -> (datei: Int, zeilen: [Int]) {
            func fehler(_ text: String) -> Fehler { b.fremdeLizenz ? .herkunft(text) : .gliederung(text) }
            let gesucht = b.beginn.lowercased()
            let treffer = klein.indices.flatMap { d in klein[d].indices.filter { klein[d][$0].contains(gesucht) && !Self.istAnweisung(kern[d][$0]) }.map { (d, $0) } }
            guard let (d, von) = treffer.first else { throw fehler("Abschnitt «\(b.beginn)» fehlt") }
            guard treffer.count == 1 else { throw fehler("Abschnitt «\(b.beginn)» kommt \(treffer.count)-mal vor") }
            var bis = kern[d].count
            if let ende = b.ende?.lowercased() {
                guard let e = klein[d].indices.first(where: { $0 > von && klein[d][$0].contains(ende) }) else { throw fehler("Ende «\(b.ende ?? "")» des Abschnitts «\(b.beginn)» fehlt") }
                bis = e
            }
            let alle = (von..<bis).filter { i in !Self.istRegel(kern[d][i]) || b.form.map { Self.passt(kern[d][i], $0) } ?? true }
            let regeln = alle.filter { Self.istRegel(kern[d][$0]) }.count
            guard (b.mindestens...b.hoechstens).contains(regeln) else {
                throw fehler("Abschnitt «\(b.beginn)» hat \(regeln) Regeln statt \(b.mindestens) bis \(b.hoechstens)")
            }
            // Mit `form` ist nur die erste Zeile sein Kommentar, die folgenden gehören zu anderem.
            return (d, b.form == nil ? alle : alle.filter { $0 == von || Self.istRegel(kern[d][$0]) })
        }

        for b in behalten {
            let (d, zeilen) = try finde(b)
            for i in zeilen { bleibt[d][i] = true }
        }
        for d in kern.indices { ergebnis.ausserhalb += kern[d].indices.filter { !bleibt[d][$0] && Self.istRegel(kern[d][$0]) }.count }

        func streiche(_ d: Int, _ i: Int, _ zaehler: WritableKeyPath<Ergebnis, Int>) {
            guard bleibt[d][i] else { return }
            bleibt[d][i] = false
            if Self.istRegel(kern[d][i]) { ergebnis[keyPath: zaehler] += 1 }
        }
        for b in entfernen {
            let (d, zeilen) = try finde(b)
            for i in zeilen { streiche(d, i, b.fremdeLizenz ? \.fremdeLizenz : \.abschnitt) }
        }
        // Was jetzt noch auf eine fremde Herkunft hinweist, hat niemand geprüft. Auch vor `entfernenNachHinweis`: Ein neuer Hinweis soll auffallen und
        // nicht still wegfallen.
        let geprueft = herkunftGeprueft.map { $0.lowercased() }
        for d in kern.indices {
            for i in kern[d].indices where bleibt[d][i] && Self.istKommentar(kern[d][i]) {
                guard let wort = Self.herkunftswort(klein[d][i]), !geprueft.contains(where: { klein[d][i].contains($0) }) else { continue }
                throw Fehler.herkunft("Zeile \(i + 1) nennt eine fremde Herkunft («\(wort)»): \(kern[d][i].prefix(200))")
            }
        }
        let hinweise = entfernenNachHinweis.map { $0.lowercased() }
        if !hinweise.isEmpty {
            for d in kern.indices {
                var fremd = false
                for i in kern[d].indices {
                    if Self.istKommentar(kern[d][i]) {
                        // Mehrere Kommentare hintereinander gehören zusammen, ausser eine Zeile ohne Buchstaben (`! ———`) trennt sie.
                        let folgt = i > 0 && Self.istKommentar(kern[d][i - 1]) && kern[d][i].contains(where: \.isLetter)
                        fremd = hinweise.contains { klein[d][i].contains($0) } || (fremd && folgt)
                        if fremd { streiche(d, i, \.hinweis) }
                    } else if !Self.istRegel(kern[d][i]) { fremd = false } else if fremd { streiche(d, i, \.hinweis) }
                }
            }
        }
        for m in entfernenZeilen {
            var getroffen = false
            for d in kern.indices {
                for i in kern[d].indices where Self.istRegel(kern[d][i]) && Self.passt(kern[d][i], m) {
                    getroffen = true
                    streiche(d, i, \.einzeln)
                }
            }
            if !getroffen { ergebnis.ohneTreffer.append(m) }
        }
        // Anweisungen (`!#if`) bleiben immer: Ein behaltener Bereich kann in einem Block liegen, der nicht gilt.
        let neu = dateien.indices.map { d in
            LoadedFile(pfad: dateien[d].pfad, data: Data(original[d].indices.map { bleibt[d][$0] || Self.istAnweisung(kern[d][$0]) ? original[d][$0] : "" }.joined(separator: "\n").utf8))
        }
        return (neu, ergebnis)
    }
}
