/// Zerlegt eine Zeile in genau einen Fall. Rein: keine Ein- und Ausgabe, keine Uhr, keine Zufallswerte,
/// gleiche Zeile gibt gleiches Ergebnis. Einen Zerleger gibt es je `SourceFormat`; wie er erzeugt wird, bestimmt
/// `FilterSyntax` (das Modell schreibt nur die Schnittstelle vor).
public protocol FilterParsing: Sendable {
    func parse(_ line: SourceLine) -> ParsedLine
}

/// Wandelt zerlegte Zeilen einer Quelle in Teile um: bereinigen, verrechnen, Selektoren prüfen, bündeln,
/// ordnen. Wirft nur, wenn die Bilanz nicht aufgeht oder eine Regel des Regelmodells abgelehnt wird; Zeilen, die nicht gehen,
/// zählen als Schicksal, nie als Fehler. Gleiche Eingabe gibt gleiche Teile in gleicher Reihenfolge.
///
/// `async`, weil die Prüfung der Selektoren (`plan.selectorVerifier`) die WKWebView braucht.
public protocol FilterConverting: Sendable {
    func convert(_ lines: [ParsedLine], plan: ExtensionPlan) async throws -> Conversion
}

/// Prüft Selektoren mit einer Wächterregel in einer echten WKWebView. Die Umwandlung arbeitet gegen eine Attrappe.
public protocol SelectorVerifying: Sendable {
    /// Die Selektoren aus `selectors`, die WebKit ablehnt. Jeder Selektor wird einzeln geprüft (eine Liste mit einem
    /// ungültigen Teil wäre als Ganzes ungültig).
    func invalid(in selectors: [String]) async throws -> Set<String>
}

/// Die Stufen der Pipeline des Kommandozeilenprogramms.
public enum Stage: String, CaseIterable, Sendable {
    case load = "laden"
    case parse = "zerlegen"
    case convert = "umwandeln"
    case verify = "pruefen"
    case publish = "ausgeben"

    public var summary: String {
        switch self {
        case .load: "Listen laden, auf Plausibilität prüfen, zwischenspeichern"
        case .parse: "Zeilen in Filter zerlegen, Bilanz der Gründe"
        case .convert: "Filter in Safari-Regeln umwandeln, verrechnen, bündeln"
        case .verify: "Selektoren prüfen, zusammensetzen, Budget, Kompilieren, Wirkungsfälle"
        case .publish: "Teil-Dateien, Manifest, Signatur, Bericht"
        }
    }
}
