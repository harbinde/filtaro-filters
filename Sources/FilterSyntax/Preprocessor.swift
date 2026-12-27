import FilterModel

/// `!#if … !#else … !#endif`: Blöcke, die nur für bestimmte Blocker gelten. Ein Block, dessen Bedingung für uns nicht
/// stimmt, zählt wie ein Kommentar (`ignored`). Wahr ist nur, was auf einen Safari-Content-Blocker zutrifft; jeder andere
/// Name, auch ein unbekannter, ist falsch. Eine Bedingung, die sich nicht lesen lässt, gilt als falsch, samt `!#else`.
enum Preprocessor {
    /// Namen, die für uns stimmen. `ext_abp`, `ext_ublock`, `ext_ubol`, `adguard`, `cap_html_filtering` stimmen nicht.
    static let trueNames: Set<String> = ["env_safari", "true"]

    enum Directive: Equatable {
        case start(Bool?)
        case otherwise
        case end
    }

    static func directive(_ text: String) -> Directive? {
        guard text.utf8.contains(B.hash) else { return nil }
        let b = B.trim(Array(text.utf8)[...])
        guard B.hasPrefix(b, "!#") else { return nil }
        let body = b.dropFirst(2)
        if B.hasPrefix(body, "if"), body.count > 2, B.isSpace(body[body.startIndex + 2]) || body[body.startIndex + 2] == B.lparen {
            return .start(evaluate(body.dropFirst(2)))
        }
        if B.hasPrefix(body, "else") { return .otherwise }
        if B.hasPrefix(body, "endif") { return .end }
        return nil
    }

    /// `true` je Zeile, die gilt. Ein Block ohne `!#endif` reicht bis zum Ende der Datei.
    static func active(_ lines: [SourceLine]) -> [Bool] {
        var out = [Bool](repeating: true, count: lines.count)
        var stack: [(value: Bool?, inElse: Bool)] = []
        for (i, line) in lines.enumerated() {
            switch directive(line.text) {
            case let .start(value)?: stack.append((value, false))
            case .otherwise?: if let last = stack.popLast() { stack.append((last.value, true)) }
            case .end?: _ = stack.popLast()
            case nil: out[i] = stack.allSatisfy { frame in frame.value.map { $0 != frame.inElse } ?? false }
            }
        }
        return out
    }

    /// `!`, `&&`, `||`, Klammern, Namen. `nil`, wenn der Ausdruck nicht lesbar ist.
    static func evaluate(_ s: ArraySlice<UInt8>) -> Bool? {
        var parser = Expression(s)
        guard let value = parser.or() else { return nil }
        parser.skipSpace()
        return parser.atEnd ? value : nil
    }

    private struct Expression {
        let s: ArraySlice<UInt8>
        var i: Int
        var depth = 0

        init(_ s: ArraySlice<UInt8>) { self.s = s; i = s.startIndex }
        var atEnd: Bool { i >= s.endIndex }

        mutating func skipSpace() { while i < s.endIndex, B.isSpace(s[i]) { i += 1 } }

        mutating func take(_ token: StaticString) -> Bool {
            skipSpace()
            guard B.hasPrefix(s[i...], token) else { return false }
            i += token.utf8CodeUnitCount
            return true
        }

        mutating func or() -> Bool? {
            guard var value = and() else { return nil }
            while take("||") { guard let r = and() else { return nil }; value = value || r }
            return value
        }

        mutating func and() -> Bool? {
            guard var value = unary() else { return nil }
            while take("&&") { guard let r = unary() else { return nil }; value = value && r }
            return value
        }

        mutating func unary() -> Bool? {
            depth += 1
            defer { depth -= 1 }
            guard depth < 50 else { return nil }
            if take("!") { return unary().map { !$0 } }
            if take("(") {
                guard let value = or(), take(")") else { return nil }
                return value
            }
            skipSpace()
            let start = i
            while i < s.endIndex, B.isAlnum(s[i]) || s[i] == B.underscore || s[i] == B.minus { i += 1 }
            return i == start ? nil : trueNames.contains(B.string(s[start..<i]))
        }
    }
}
