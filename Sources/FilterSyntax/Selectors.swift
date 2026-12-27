import FilterModel

enum SelectorAnalysis {
    /// Pseudoklassen, die eine Erweiterung der Filtersyntax sind und sich nicht in CSS umschreiben lassen.
    static let extended: Set<String> = [
        "has-text", "contains", "-abp-contains", "-abp-properties", "properties", "matches-css", "matches-css-before",
        "matches-css-after", "matches-path", "matches-media", "matches-attr", "matches-prop", "matches-property",
        "xpath", "upward", "nth-ancestor", "min-text-length", "others", "watch-attr", "if", "if-not", "not-text",
    ]
    /// Stil vorgeben oder entfernen statt ausblenden.
    static let styleOrRemove: Set<String> = ["style", "remove", "remove-attr", "remove-class"]

    enum Outcome {
        case css([UInt8])
        case unsupported(Reason)
    }

    /// Schreibt `:-abp-has(` und `:-ext-has(` in `:has(` um und erkennt erweiterte Selektoren (Name der Pseudoklasse
    /// im Grund). Danach folgt die strukturelle Prüfung. Alles andere bleibt unverändert, auch Leerraum.
    static func analyze(_ s: ArraySlice<UInt8>) -> Outcome {
        var out: [UInt8] = []
        out.reserveCapacity(s.count)
        var quote: UInt8 = 0
        var escaped = false
        var bracket = 0
        var i = s.startIndex
        let end = s.endIndex
        while i < end {
            let c = s[i]
            if escaped { out.append(c); escaped = false; i += 1; continue }
            if c == B.backslash { out.append(c); escaped = true; i += 1; continue }
            if quote != 0 { out.append(c); if c == quote { quote = 0 }; i += 1; continue }
            if c == B.quote1 || c == B.quote2 { quote = c; out.append(c); i += 1; continue }
            if c == B.lbracket { bracket += 1; out.append(c); i += 1; continue }
            if c == B.rbracket { if bracket > 0 { bracket -= 1 }; out.append(c); i += 1; continue }
            if bracket > 0 { out.append(c); i += 1; continue }
            if c == B.colon {
                if i + 1 < end, s[i + 1] == B.colon { out.append(c); out.append(c); i += 2; continue }
                var j = i + 1
                while j < end, B.isAlnum(s[j]) || s[j] == B.minus || s[j] == B.underscore { j += 1 }
                if j > i + 1, j < end, s[j] == B.lparen {
                    let name = B.lowered(s[(i + 1)..<j])
                    if name == "-abp-has" || name == "-ext-has" {
                        out.append(contentsOf: Array(":has".utf8))
                        i = j
                        continue
                    }
                    if styleOrRemove.contains(name) { return .unsupported(.styleOrRemove) }
                    if extended.contains(name) || name.hasPrefix("-abp-") || name.hasPrefix("-ext-") {
                        return .unsupported(.extendedSelector(name))
                    }
                }
            }
            out.append(c)
            i += 1
        }
        if let problem = structuralProblem(out) {
            // AdGuard schreibt Stile als `##sel { prop: wert }`: das ist eine Stilvorgabe, kein kaputter Selektor.
            if problem == "unerlaubtes Zeichen", out.contains(B.lbrace), B.trim(out[...]).last == B.rbrace { return .unsupported(.styleOrRemove) }
            return .unsupported(.invalidSelector)
        }
        return .css(out)
    }

    /// Offene Klammern oder Anführungszeichen, eingeschleuste Regeln (`{`, `}`, `;`), leere Teile der Liste.
    static func structuralProblem(_ s: [UInt8]) -> String? {
        var stack: [UInt8] = []
        var quote: UInt8 = 0
        var escaped = false
        var segmentHasContent = false
        var i = 0
        while i < s.count {
            let c = s[i]
            defer { i += 1 }
            if escaped { escaped = false; segmentHasContent = true; continue }
            if c == B.backslash { escaped = true; continue }
            if quote != 0 { if c == quote { quote = 0 }; continue }
            switch c {
            case B.quote1, B.quote2: quote = c; segmentHasContent = true
            case B.lbrace, B.rbrace, B.semicolon: return "unerlaubtes Zeichen"
            case B.slash:
                if i + 1 < s.count, s[i + 1] == B.star { return "Kommentar" }
                segmentHasContent = true
            case B.lparen: stack.append(B.rparen); segmentHasContent = true
            case B.lbracket: stack.append(B.rbracket); segmentHasContent = true
            case B.rparen, B.rbracket: if stack.popLast() != c { return "unbalancierte Klammer" }
            case B.comma:
                if stack.isEmpty {
                    if !segmentHasContent { return "leerer Teil" }
                    segmentHasContent = false
                }
            default: if !B.isSpace(c) { segmentHasContent = true }
            }
        }
        if quote != 0 { return "Anführungszeichen offen" }
        if !stack.isEmpty { return "Klammer offen" }
        if escaped { return "Backslash am Ende" }
        if !segmentHasContent { return "leer" }
        return nil
    }
}
