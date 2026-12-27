/// Schreibt einen regulären Ausdruck einer Liste in die Teilmenge um, die WebKit kennt:
/// `|` wird in mehrere Ausdrücke aufgelöst, `{n,m}` ausgeschrieben, `\d` und `\w` werden Zeichenklassen.
/// `nil`, wenn es nicht geht. Ein Ausdruck ist dann `regexNotSupported`, nie ungefähr übersetzt.
enum RegexTranslation {
    /// Mehr Wiederholungen eines Zeichens, das fast alles trifft (`.`, `[^/]`), lehnen wir ab: Ein einziger Ausdruck wie
    /// `ads.{100,}` hängt den Compiler von WebKit auf.
    static let maxWideRepeat = 20
    /// Längster ausgeschriebener Ausdruck.
    static let maxLength = 1_000

    private static let schemes = ["http:", "https:", "https?:", "http.:", "https.:"]

    static func translate(_ text: String, maxAlternatives: Int) -> [String]? {
        var parser = Parser(Array(text.utf8), limit: max(maxAlternatives, 1) * 4)
        guard let alternatives = parser.alternatives(top: true), parser.atEnd else { return nil }
        guard !alternatives.isEmpty, alternatives.count <= maxAlternatives else { return nil }
        var out: [String] = []
        for bytes in alternatives {
            var filter = String(decoding: bytes, as: UTF8.self)
            while filter.hasSuffix(".*") && !filter.hasSuffix(#"\.*"#) { filter.removeLast(2) }
            if filter == "^" || filter.isEmpty { return nil }
            // Beginnt der Ausdruck mit dem Schema, ist der Anfang der Adresse gemeint. Ohne Anker müsste WebKit an jeder
            // Stelle neu beginnen; das ist der teure Fall.
            if schemes.contains(where: { filter.hasPrefix($0) }) { filter = "^" + filter }
            guard filter.utf8.count <= maxLength else { return nil }
            if !out.contains(filter) { out.append(filter) }
        }
        return out
    }

    private struct Atom {
        /// Mehrere Fassungen, wenn die Gruppe ein `|` enthielt.
        var variants: [[UInt8]]
        /// Trifft fast jedes Zeichen (`.` oder eine verneinte Klasse).
        var isWide = false
        var isGroup = false
    }

    private struct Parser {
        let s: [UInt8]
        var i = 0
        let limit: Int
        var depth = 0

        init(_ s: [UInt8], limit: Int) { self.s = s; self.limit = limit }
        var atEnd: Bool { i >= s.count }
        private var current: UInt8? { i < s.count ? s[i] : nil }

        /// Alle Fassungen bis zum Ende oder zur schliessenden Klammer.
        mutating func alternatives(top: Bool) -> [[UInt8]]? {
            depth += 1
            defer { depth -= 1 }
            guard depth < 20 else { return nil }
            var done: [[UInt8]] = []
            var running: [[UInt8]] = [[]]
            var empty = true
            while let c = current {
                if c == UInt8(ascii: "|") {
                    if empty { return nil }
                    done += running; running = [[]]; empty = true; i += 1
                    continue
                }
                if c == UInt8(ascii: ")") { if top { return nil }; break }
                empty = false
                // Anker nur ganz am Rand; ob der Rand stimmt, prüft am Schluss `RegexCheck` am fertigen Ausdruck.
                if c == UInt8(ascii: "^") || c == UInt8(ascii: "$") {
                    i += 1
                    if let q = current, "*+?{".utf8.contains(q) { return nil }
                    running = running.map { $0 + [c] }
                    continue
                }
                guard var atom = self.atom(), let quantified = quantify(&atom) else { return nil }
                var next: [[UInt8]] = []
                for r in running { for q in quantified { next.append(r + q) } }
                guard next.count <= limit, next.allSatisfy({ $0.count <= RegexTranslation.maxLength * 2 }) else { return nil }
                running = next
            }
            if empty { return nil }
            done += running
            return done.count <= limit ? done : nil
        }

        private mutating func quantify(_ atom: inout Atom) -> [[UInt8]]? {
            guard let q = current, "*+?{".utf8.contains(q) else { return atom.variants }
            i += 1
            var low = 0, high: Int?
            switch q {
            case UInt8(ascii: "?"): high = 1
            case UInt8(ascii: "+"): low = 1
            case UInt8(ascii: "*"): break
            default:
                guard let first = number() else { return nil }
                low = first; high = first
                if current == UInt8(ascii: ",") { i += 1; high = number() }
                guard current == UInt8(ascii: "}") else { return nil }
                i += 1
                if let high, high < low { return nil }
            }
            // Genügsame Fassung (`+?`): Für «trifft oder nicht» ohne Bedeutung.
            if current == UInt8(ascii: "?") { i += 1 }
            if let next = current, "*+?{".utf8.contains(next) { return nil }
            if max(low, high ?? 0) > 100 || (atom.isWide && max(low, high ?? 0) > RegexTranslation.maxWideRepeat) { return nil }
            if high == 0 { return [[]] }
            if atom.variants.count > 1 {
                if low == 1, high == 1 { return atom.variants }
                return low == 0 && high == 1 ? atom.variants + [[]] : nil
            }
            var one = atom.variants[0]
            if atom.isGroup {
                if one.contains(UInt8(ascii: "$")) { return nil }
                one = [UInt8(ascii: "(")] + one + [UInt8(ascii: ")")]
            }
            var out: [UInt8] = []
            switch (low, high) {
            case (0, 1?): out = one + [UInt8(ascii: "?")]
            case (0, nil): out = one + [UInt8(ascii: "*")]
            case (1, nil): out = one + [UInt8(ascii: "+")]
            default:
                for _ in 0..<low { out += one }
                if let high { for _ in low..<high { out += one + [UInt8(ascii: "?")] } } else { out += one + [UInt8(ascii: "*")] }
            }
            return [out]
        }

        private mutating func number() -> Int? {
            var value = 0, digits = 0
            while let c = current, c >= 48, c <= 57 { value = value * 10 + Int(c - 48); digits += 1; i += 1; if digits > 5 { return nil } }
            return digits == 0 ? nil : value
        }

        private mutating func atom() -> Atom? {
            guard let c = current else { return nil }
            switch c {
            case UInt8(ascii: "("):
                i += 1
                if current == UInt8(ascii: "?") {
                    guard i + 1 < s.count, s[i + 1] == UInt8(ascii: ":") else { return nil }
                    i += 2
                }
                guard let inner = alternatives(top: false), current == UInt8(ascii: ")") else { return nil }
                i += 1
                return Atom(variants: inner, isWide: Self.isWide(inner), isGroup: true)
            case UInt8(ascii: "["): return characterClass()
            case UInt8(ascii: "\\"):
                guard i + 1 < s.count else { return nil }
                let n = s[i + 1]
                i += 2
                switch n {
                case UInt8(ascii: "d"): return Atom(variants: [Array("[0-9]".utf8)])
                case UInt8(ascii: "w"): return Atom(variants: [Array("[a-zA-Z0-9_]".utf8)])
                case UInt8(ascii: "D"): return Atom(variants: [Array("[^0-9]".utf8)], isWide: true)
                case UInt8(ascii: "W"): return Atom(variants: [Array("[^a-zA-Z0-9_]".utf8)], isWide: true)
                case UInt8(ascii: "S"): return Atom(variants: [[UInt8(ascii: ".")]], isWide: true)
                default:
                    if Self.isAlnum(n) || n >= 0x80 || n <= 32 { return nil }
                    return Atom(variants: [Self.literal(n)])
                }
            case UInt8(ascii: "."): i += 1; return Atom(variants: [[c]], isWide: true)
            case UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "?"), UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "]"): return nil
            default:
                if c <= 32 || c >= 0x7F { return nil }
                i += 1
                return Atom(variants: [Self.literal(c)])
            }
        }

        private mutating func characterClass() -> Atom? {
            i += 1
            var out: [UInt8] = [UInt8(ascii: "[")]
            var negated = false
            if current == UInt8(ascii: "^") { negated = true; out.append(UInt8(ascii: "^")); i += 1 }
            if current == UInt8(ascii: "]") { return nil }
            while let c = current, c != UInt8(ascii: "]") {
                if c == UInt8(ascii: "\\") {
                    guard i + 1 < s.count else { return nil }
                    let n = s[i + 1]
                    i += 2
                    switch n {
                    case UInt8(ascii: "d"): out += Array("0-9".utf8)
                    case UInt8(ascii: "w"): out += Array("a-zA-Z0-9_".utf8)
                    default:
                        if Self.isAlnum(n) || n >= 0x80 || n <= 32 { return nil }
                        if n == UInt8(ascii: "\\") || n == UInt8(ascii: "]") || n == UInt8(ascii: "^") || n == UInt8(ascii: "-") || n == UInt8(ascii: "[") {
                            out.append(UInt8(ascii: "\\"))
                        }
                        out.append(n)
                    }
                    continue
                }
                if c <= 32 || c >= 0x7F || c == UInt8(ascii: "[") { return nil }
                out.append(c)
                i += 1
            }
            guard current == UInt8(ascii: "]") else { return nil }
            i += 1
            out.append(UInt8(ascii: "]"))
            return Atom(variants: [out], isWide: negated)
        }

        private static func isWide(_ variants: [[UInt8]]) -> Bool {
            variants.contains { v in
                v.indices.contains { k in
                    (v[k] == UInt8(ascii: ".") && (k == 0 || v[k - 1] != UInt8(ascii: "\\")))
                        || (v[k] == UInt8(ascii: "[") && k + 1 < v.count && v[k + 1] == UInt8(ascii: "^"))
                }
            }
        }

        private static func isAlnum(_ c: UInt8) -> Bool { (c >= 48 && c <= 57) || ((c | 0x20) >= 97 && (c | 0x20) <= 122) }

        private static func literal(_ c: UInt8) -> [UInt8] {
            #".+*?()[]{}|\^$"#.utf8.contains(c) ? [UInt8(ascii: "\\"), c] : [c]
        }
    }
}
