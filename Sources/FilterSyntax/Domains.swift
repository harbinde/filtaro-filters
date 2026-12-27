import FilterModel

enum DomainParsing {
    /// Zeichen, die in einem Host vorkommen dürfen. Nicht-ASCII ist erlaubt (Umlaute; die Umwandlung in Punycode macht
    /// der Umwandler).
    @inline(__always) static func isHostByte(_ c: UInt8) -> Bool {
        B.isAlnum(c) || c == B.minus || c == B.underscore || c == B.dot || c >= 0x80
    }

    static func isValidHost(_ s: ArraySlice<UInt8>) -> Bool {
        guard let first = s.first, let last = s.last, first != B.dot, last != B.dot else { return false }
        var previousDot = false
        for c in s {
            guard isHostByte(c) else { return false }
            if c == B.dot { if previousDot { return false }; previousDot = true } else { previousDot = false }
        }
        return true
    }

    /// `a.com|~b.a.com` (`|` bei Optionen) oder `a.com,~b.a.com` (`,` vor `##`). `nil`, wenn ein Eintrag keine
    /// brauchbare Domain ist (regulärer Ausdruck, Pfad, Port, Platzhalter mitten im Namen, leerer Name nach `~`).
    /// Leere Einträge (`a,,b`) werden übersprungen.
    static func parse(_ s: ArraySlice<UInt8>, separator: UInt8) -> DomainScope? {
        var include: [DomainEntry] = [], exclude: [DomainEntry] = []
        for raw in B.split(s, separator) {
            var e = B.trim(raw)
            if e.isEmpty { continue }
            var negated = false
            if e.first == B.tilde { negated = true; e = B.trim(e.dropFirst()) }
            var wildcard = false
            if e.count > 2, e[e.endIndex - 1] == B.star, e[e.endIndex - 2] == B.dot {
                wildcard = true
                e = e.dropLast(2)
            }
            guard isValidHost(e) else { return nil }
            let entry = DomainEntry(B.lowered(e), wildcardTLD: wildcard)
            if negated { exclude.append(entry) } else { include.append(entry) }
        }
        return DomainScope(include: include, exclude: exclude)
    }
}
