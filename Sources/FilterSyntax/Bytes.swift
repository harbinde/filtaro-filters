/// Hilfen für das Arbeiten auf UTF-8-Bytes. Alle Trennzeichen der Filtersyntax sind ASCII, darum ist das Zerschneiden
/// auf Byte-Ebene auch für Umlaute und andere Nicht-ASCII-Zeichen sicher (UTF-8 hat keine ASCII-Bytes in Folgebytes).
enum B {
    static let tab: UInt8 = 0x09, space: UInt8 = 0x20, bang: UInt8 = 0x21, quote2: UInt8 = 0x22, hash: UInt8 = 0x23
    static let dollar: UInt8 = 0x24, percent: UInt8 = 0x25, quote1: UInt8 = 0x27, lparen: UInt8 = 0x28, rparen: UInt8 = 0x29
    static let star: UInt8 = 0x2A, plus: UInt8 = 0x2B, comma: UInt8 = 0x2C, minus: UInt8 = 0x2D, dot: UInt8 = 0x2E, slash: UInt8 = 0x2F
    static let colon: UInt8 = 0x3A, semicolon: UInt8 = 0x3B, equals: UInt8 = 0x3D, question: UInt8 = 0x3F, at: UInt8 = 0x40
    static let lbracket: UInt8 = 0x5B, backslash: UInt8 = 0x5C, rbracket: UInt8 = 0x5D, caret: UInt8 = 0x5E, underscore: UInt8 = 0x5F
    static let lbrace: UInt8 = 0x7B, pipe: UInt8 = 0x7C, rbrace: UInt8 = 0x7D, tilde: UInt8 = 0x7E

    @inline(__always) static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || (c >= 0x09 && c <= 0x0D) }
    @inline(__always) static func isDigit(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x39 }
    @inline(__always) static func isAlpha(_ c: UInt8) -> Bool { (c | 0x20) >= 0x61 && (c | 0x20) <= 0x7A }
    @inline(__always) static func isAlnum(_ c: UInt8) -> Bool { isDigit(c) || isAlpha(c) }
    @inline(__always) static func lower(_ c: UInt8) -> UInt8 { c >= 0x41 && c <= 0x5A ? c + 32 : c }

    static func trim(_ s: ArraySlice<UInt8>) -> ArraySlice<UInt8> {
        var lo = s.startIndex, hi = s.endIndex
        while lo < hi, isSpace(s[lo]) { lo += 1 }
        while hi > lo, isSpace(s[hi - 1]) { hi -= 1 }
        return s[lo..<hi]
    }

    static func string(_ s: ArraySlice<UInt8>) -> String { String(decoding: s, as: UTF8.self) }

    /// Klein geschrieben. Reines ASCII wird byteweise gewandelt, sonst gilt die Kleinschreibung der Standardbibliothek
    /// (ohne Gebietsschema, also bei jedem Lauf gleich).
    static func lowered(_ s: ArraySlice<UInt8>) -> String {
        var ascii = true
        for c in s where c >= 0x80 { ascii = false; break }
        if ascii { return String(decoding: s.map(lower), as: UTF8.self) }
        return String(decoding: s, as: UTF8.self).lowercased()
    }

    static func hasPrefix(_ s: ArraySlice<UInt8>, _ p: StaticString) -> Bool {
        let n = p.utf8CodeUnitCount
        guard s.count >= n else { return false }
        return p.withUTF8Buffer { buf in
            for k in 0..<n where s[s.startIndex + k] != buf[k] { return false }
            return true
        }
    }

    /// Zerlegt bei `separator`, ohne etwas zu verwerfen (auch leere Teile bleiben).
    static func split(_ s: ArraySlice<UInt8>, _ separator: UInt8) -> [ArraySlice<UInt8>] {
        var out: [ArraySlice<UInt8>] = []
        var i = s.startIndex
        while true {
            var j = i
            while j < s.endIndex, s[j] != separator { j += 1 }
            out.append(s[i..<j])
            if j >= s.endIndex { break }
            i = j + 1
        }
        return out
    }
}
