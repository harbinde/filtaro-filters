/// Umschreiben und Einordnen von Selektoren. Die Prüfung selbst macht `SelectorVerifying` in der WKWebView.
enum SelectorRewrite {
    /// WebKit lehnt `:has()` in `:has()` ab. `A:has(B:has(C))` heisst dasselbe wie `A:has(B C)`, solange das innere `:has()`
    /// am Ende steht. `nil`, wenn es verschachtelt ist und sich nicht umschreiben lässt. Ohne Verschachtelung unverändert.
    static func flattenNestedHas(_ selector: String) -> String? {
        var s = Array(selector.utf8)
        guard count(of: s[...]) > 1 else { return selector }
        for _ in 0..<20 {
            guard let outer = firstNested(s) else { return String(decoding: s, as: UTF8.self) }
            var parts: [[UInt8]] = []
            for alternative in split(s[outer]) {
                guard count(of: alternative) > 0 else { parts.append(Array(alternative)); continue }
                guard let flat = flatten(alternative) else { return nil }
                parts += flat
            }
            s.replaceSubrange(outer, with: Array(parts.joined(separator: [UInt8(ascii: ",")])))
        }
        return nil
    }

    /// Pseudoklassen und -elemente, die jedes Safari ab 26.0 kennt. Alles andere kommt einzeln in eine eigene Regel:
    /// Der Build läuft mit einem neueren WebKit als iOS 26.0, und ein dort unbekannter Name würde das ganze Paket mitreissen.
    static let known: Set<String> = [
        "has", "not", "is", "where", "empty", "root", "scope", "lang", "dir", "link", "visited", "any-link", "target", "hover", "active",
        "focus", "focus-within", "focus-visible", "checked", "disabled", "enabled", "required", "optional", "read-only", "read-write",
        "placeholder-shown", "valid", "invalid", "indeterminate", "default", "first-child", "last-child", "only-child", "first-of-type",
        "last-of-type", "only-of-type", "nth-child", "nth-last-child", "nth-of-type", "nth-last-of-type", "before", "after",
        "first-line", "first-letter", "marker", "placeholder", "selection", "host", "defined",
    ]

    static func usesOnlyKnownPseudos(_ selector: String) -> Bool {
        let s = Array(selector.utf8)
        var ok = true
        scan(s[...]) { i, _ in
            guard s[i] == UInt8(ascii: ":"), i == 0 || s[i - 1] != UInt8(ascii: ":") else { return true }
            var j = i + 1
            if j < s.count, s[j] == UInt8(ascii: ":") { j += 1 }
            let start = j
            while j < s.count, isNameByte(s[j]) { j += 1 }
            if !known.contains(String(decoding: s[start..<j], as: UTF8.self).lowercased()) { ok = false; return false }
            return true
        }
        return ok
    }

    // MARK: Intern

    private static let has = Array(":has(".utf8)

    private static func isNameByte(_ c: UInt8) -> Bool {
        (c >= 48 && c <= 57) || ((c | 0x20) >= 97 && (c | 0x20) <= 122) || c == UInt8(ascii: "-") || c == UInt8(ascii: "_") || c >= 0x80
    }

    /// Besucht jedes Zeichen ausserhalb von Anführungszeichen, `[…]` und Maskierungen, mit der Klammertiefe davor.
    private static func scan(_ s: ArraySlice<UInt8>, _ visit: (_ index: Int, _ depth: Int) -> Bool) {
        var quote: UInt8 = 0, square = 0, depth = 0
        var i = s.startIndex
        while i < s.endIndex {
            let c = s[i]
            if c == UInt8(ascii: "\\") { i += 2; continue }
            if quote != 0 { if c == quote { quote = 0 }; i += 1; continue }
            if c == UInt8(ascii: "\"") || c == UInt8(ascii: "'") { quote = c; i += 1; continue }
            if c == UInt8(ascii: "[") { square += 1; i += 1; continue }
            if c == UInt8(ascii: "]") { square -= 1; i += 1; continue }
            if square > 0 { i += 1; continue }
            if c == UInt8(ascii: ")") { depth -= 1 }
            if !visit(i, depth) { return }
            if c == UInt8(ascii: "(") { depth += 1 }
            i += 1
        }
    }

    private static func isHas(_ s: ArraySlice<UInt8>, at i: Int) -> Bool {
        i + has.count <= s.endIndex && s[i..<(i + has.count)].elementsEqual(has) { ($0 | 0x20) == ($1 | 0x20) }
    }

    private static func count(of s: ArraySlice<UInt8>) -> Int {
        var n = 0
        scan(s) { i, _ in if isHas(s, at: i) { n += 1 }; return true }
        return n
    }

    /// Inhalt der ersten `:has(…)`, die selbst ein `:has(` enthält.
    private static func firstNested(_ s: [UInt8]) -> Range<Int>? {
        var starts: [(content: Int, depth: Int)] = []
        var found: Range<Int>?
        scan(s[...]) { i, depth in
            if isHas(s[...], at: i) { starts.append((i + has.count, depth)) }
            if s[i] == UInt8(ascii: ")"), let last = starts.last, last.depth == depth {
                starts.removeLast()
                if count(of: s[last.content..<i]) > 0 { found = last.content..<i; return false }
            }
            return true
        }
        return found
    }

    /// Teilt an den Kommas der obersten Ebene.
    private static func split(_ s: ArraySlice<UInt8>) -> [ArraySlice<UInt8>] {
        var out: [ArraySlice<UInt8>] = []
        var start = s.startIndex
        scan(s) { i, depth in
            if s[i] == UInt8(ascii: ","), depth == 0 { out.append(s[start..<i]); start = i + 1 }
            return true
        }
        out.append(s[start...])
        return out
    }

    /// `X:has(Y1, Y2)` → `X Y1`, `X Y2`. `nil`, wenn hinter dem inneren `:has()` noch etwas folgt oder es tiefer steckt.
    private static func flatten(_ s: ArraySlice<UInt8>) -> [[UInt8]]? {
        var start: Int?, end: Int?
        scan(s) { i, depth in
            if start == nil, isHas(s, at: i) {
                if depth != 0 { return false }
                start = i
            } else if let _ = start, end == nil, s[i] == UInt8(ascii: ")"), depth == 0 {
                end = i
                return false
            }
            return true
        }
        guard let start, let end, s[(end + 1)...].allSatisfy(isSpace) else { return nil }
        var head = Array(s[..<start])
        if head.last.map({ isSpace($0) || ">+~".utf8.contains($0) }) ?? true { head.append(UInt8(ascii: "*")) }
        return split(s[(start + has.count)..<end]).map { inner in
            head + [UInt8(ascii: " ")] + inner.drop(while: isSpace)
        }
    }

    private static func isSpace(_ c: UInt8) -> Bool { c == 32 || (c >= 9 && c <= 13) }
}
