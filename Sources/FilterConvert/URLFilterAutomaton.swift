/// Prüft, ob ein übersetzter `url-filter` eine Adresse trifft, ohne je zurückzuspringen: Der Aufwand ist immer höchstens
/// Länge mal Zustände. Die Ausdrücke kommen aus fremden Listen, und mit einem gewöhnlichen Regex-Modul brauchte schon einer
/// von ihnen an einer einzigen Adresse Minuten. Kennt nur die Teilmenge, die `RegexTranslation` ausgibt.
struct URLFilterAutomaton: Sendable {
    private struct Matcher: Sendable {
        var set: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
        mutating func insert(_ c: UInt8) {
            let bit = UInt64(1) << UInt64(c & 63)
            switch c >> 6 { case 0: set.0 |= bit; case 1: set.1 |= bit; case 2: set.2 |= bit; default: set.3 |= bit }
        }
        mutating func insertIgnoringCase(_ c: UInt8) {
            insert(c)
            if (c | 0x20) >= 97, (c | 0x20) <= 122 { insert(c ^ 0x20) }
        }
        mutating func invert() { set = (~set.0, ~set.1, ~set.2, ~set.3) }
        func contains(_ c: UInt8) -> Bool {
            let word = switch c >> 6 { case 0: set.0; case 1: set.1; case 2: set.2; default: set.3 }
            return word & (UInt64(1) << UInt64(c & 63)) != 0
        }
    }
    private indirect enum Node { case char(Matcher), sequence([Node]), optional(Node), many(Node) }
    private enum State: Sendable { case char(Matcher, Int), split(Int, Int), accept }

    private var states: [State] = [.accept]
    private var start = 0
    private var anchoredStart = false
    private var anchoredEnd = false

    /// `nil`, wenn der Ausdruck ausserhalb der Teilmenge liegt.
    init?(_ filter: String) {
        var s = Array(filter.utf8)[...]
        if s.first == UInt8(ascii: "^") { anchoredStart = true; s = s.dropFirst() }
        if s.last == UInt8(ascii: "$"), s.dropLast().last != UInt8(ascii: "\\") { anchoredEnd = true; s = s.dropLast() }
        guard let node = Self.sequence(&s, depth: 0), s.isEmpty else { return nil }
        start = build(node, next: 0)
    }

    func matches(_ url: [UInt8]) -> Bool {
        var current: [Int] = [], next: [Int] = []
        var mark = [Int](repeating: -1, count: states.count)
        var hit = false
        func add(_ first: Int, _ step: Int, _ list: inout [Int]) {
            var stack = [first]
            while let s = stack.popLast() {
                if mark[s] == step { continue }
                mark[s] = step
                switch states[s] {
                case let .split(a, b): stack.append(b); stack.append(a)
                case .accept: if !anchoredEnd || step == url.count { hit = true }
                case .char: list.append(s)
                }
            }
        }
        add(start, 0, &current)
        for (i, c) in url.enumerated() {
            if hit { return true }
            next.removeAll(keepingCapacity: true)
            for s in current { if case let .char(m, to) = states[s], m.contains(c) { add(to, i + 1, &next) } }
            if !anchoredStart { add(start, i + 1, &next) }
            swap(&current, &next)
        }
        return hit
    }

    private mutating func build(_ node: Node, next: Int) -> Int {
        switch node {
        case let .char(m): states.append(.char(m, next)); return states.count - 1
        case let .sequence(nodes): return nodes.reversed().reduce(next) { build($1, next: $0) }
        case let .optional(n):
            let inner = build(n, next: next)
            states.append(.split(inner, next))
            return states.count - 1
        case let .many(n):
            let loop = states.count
            states.append(.accept)  // Platz für die Schleife
            states[loop] = .split(build(n, next: loop), next)
            return loop
        }
    }

    private static func sequence(_ s: inout ArraySlice<UInt8>, depth: Int) -> Node? {
        guard depth < 20 else { return nil }
        var nodes: [Node] = []
        while let c = s.first, c != UInt8(ascii: ")") {
            s = s.dropFirst()
            let atom: Node
            switch c {
            case UInt8(ascii: "("):
                guard let inner = sequence(&s, depth: depth + 1), s.first == UInt8(ascii: ")") else { return nil }
                s = s.dropFirst()
                atom = inner
            case UInt8(ascii: "["): guard let m = characterClass(&s) else { return nil }; atom = .char(m)
            case UInt8(ascii: "."): var m = Matcher(); m.invert(); atom = .char(m)
            case UInt8(ascii: "\\"):
                guard let e = s.first else { return nil }
                s = s.dropFirst()
                var m = Matcher(); m.insertIgnoringCase(e); atom = .char(m)
            case UInt8(ascii: "*"), UInt8(ascii: "+"), UInt8(ascii: "?"), UInt8(ascii: "^"), UInt8(ascii: "$"), UInt8(ascii: "|"): return nil
            default: var m = Matcher(); m.insertIgnoringCase(c); atom = .char(m)
            }
            switch s.first {
            case UInt8(ascii: "?"): s = s.dropFirst(); nodes.append(.optional(atom))
            case UInt8(ascii: "*"): s = s.dropFirst(); nodes.append(.many(atom))
            case UInt8(ascii: "+"): s = s.dropFirst(); nodes += [atom, .many(atom)]
            default: nodes.append(atom)
            }
        }
        return .sequence(nodes)
    }

    private static func characterClass(_ s: inout ArraySlice<UInt8>) -> Matcher? {
        var m = Matcher()
        var negated = false
        if s.first == UInt8(ascii: "^") { negated = true; s = s.dropFirst() }
        func take() -> UInt8? {
            guard var c = s.first else { return nil }
            s = s.dropFirst()
            if c == UInt8(ascii: "\\") { guard let e = s.first else { return nil }; c = e; s = s.dropFirst() }
            return c
        }
        while let c = s.first, c != UInt8(ascii: "]") {
            guard let low = take() else { return nil }
            if s.first == UInt8(ascii: "-"), let after = s.dropFirst().first, after != UInt8(ascii: "]") {
                s = s.dropFirst()
                guard let high = take(), high >= low else { return nil }
                for x in low...high { m.insertIgnoringCase(x) }
            } else { m.insertIgnoringCase(low) }
        }
        guard s.first == UInt8(ascii: "]") else { return nil }
        s = s.dropFirst()
        if negated { m.invert() }
        return m
    }
}

/// Trifft ein `url-filter` eine der Adressen? Für Prüfungen ausserhalb von WebKit. Ein Ausdruck, den der Automat nicht kennt, gilt als
/// Treffer: Bei einer Schutzprüfung ist falscher Alarm besser als Schweigen.
public enum URLFilterMatch {
    public static func matches(_ filter: String, any urls: [String]) -> Bool {
        if filter == ".*" { return true }
        guard let a = URLFilterAutomaton(filter) else { return true }
        return urls.contains { a.matches(Array($0.utf8)) }
    }
}
