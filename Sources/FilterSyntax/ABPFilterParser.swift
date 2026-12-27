import FilterModel

/// Zerleger für die Filtersyntax von Adblock Plus samt den Erweiterungen von uBlock Origin und AdGuard, soweit sie in
/// den Listen vorkommen. Rein: gleiche Zeile gibt gleiches Ergebnis, keine Ein- und Ausgabe,
/// kein Absturz bei beliebiger Eingabe. Jede Zeile wird genau ein Fall; nichts wird still verworfen oder geraten.
public struct ABPFilterParser: FilterParsing {
    /// Längere Zeilen gelten als fehlerhaft (`malformed`), damit eine kaputte Liste den Lauf nicht ausbremst.
    public static let maxLineBytes = 16_384

    public init() {}

    public func parse(_ line: SourceLine) -> ParsedLine {
        let all = Array(line.text.utf8)
        var lo = 0
        if all.count >= 3, all[0] == 0xEF, all[1] == 0xBB, all[2] == 0xBF { lo = 3 }
        let trimmed = B.trim(all[lo...])
        guard let first = trimmed.first else { return .ignored(line) }
        if first == B.bang { return .ignored(line) }
        if first == B.hash, trimmed.count == 1 || B.isSpace(trimmed[trimmed.startIndex + 1]) { return .ignored(line) }
        if first == B.lbracket, trimmed.last == B.rbracket {
            let inner = B.lowered(trimmed)
            if inner.contains("adblock") || inner.contains("ublock") || inner.contains("adguard") { return .ignored(line) }
        }
        if trimmed.count > Self.maxLineBytes { return .unsupported(.malformed, line) }
        for c in trimmed where (c < 0x20 && c != B.tab) || c == 0x7F { return .unsupported(.malformed, line) }
        let b = Array(trimmed)
        if let cosmetic = Cosmetic.find(b) { return cosmetic.parse(b, line) }
        return Network.parse(b, line)
    }
}

// MARK: Ausblendregeln

struct Cosmetic {
    enum Kind { case css, extended, script }
    let prefixEnd: Int
    let isException: Bool
    let kind: Kind
    let contentStart: Int

    /// Bytes, die vor dem `#` einer Netzwerkzeile vorkommen, nie aber in der Domainliste einer Ausblendregel.
    @inline(__always) private static func isNetworkByte(_ c: UInt8) -> Bool {
        switch c {
        case B.slash, B.pipe, B.dollar, B.caret, B.quote2, B.quote1, B.lparen, B.rparen, B.lbracket, B.rbracket, B.at,
             B.equals, B.question, B.percent, B.lbrace, B.rbrace, B.backslash, B.bang, B.semicolon, 0x26, 0x3C, 0x3E: true
        default: false
        }
    }

    /// Findet den Trenner (`##`, `#@#`, `#?#`, `#@?#`, `#$#`, `#@$#`, `#%#`, `#@%#`, `#$?#`). Nur das erste `#` zählt: Steht
    /// davor etwas, das in keiner Domainliste vorkommt (`/`, `|`, `$` …), ist es eine Netzwerkzeile.
    static func find(_ b: [UInt8]) -> Cosmetic? {
        guard let i = b.firstIndex(of: B.hash) else { return nil }
        for k in 0..<i where isNetworkByte(b[k]) { return nil }
        let n = b.count
        var j = i + 1
        guard j < n else { return nil }
        var exception = false
        var kind = Kind.css
        if b[j] == B.hash { return Cosmetic(prefixEnd: i, isException: false, kind: .css, contentStart: j + 1) }
        if b[j] == B.at { exception = true; j += 1 }
        guard j < n else { return nil }
        switch b[j] {
        case B.question: kind = .extended; j += 1
        case B.dollar:
            kind = .script; j += 1
            if j < n, b[j] == B.question { j += 1 }
        case B.percent: kind = .script; j += 1
        default: break
        }
        guard j < n, b[j] == B.hash else { return nil }
        return Cosmetic(prefixEnd: i, isException: exception, kind: kind, contentStart: j + 1)
    }

    func parse(_ b: [UInt8], _ line: SourceLine) -> ParsedLine {
        let content = B.trim(b[contentStart...])
        if content.isEmpty { return .unsupported(.malformed, line) }
        if kind == .script {
            return .unsupported(content.contains(B.lbrace) ? .styleOrRemove : .scriptlet, line)
        }
        if B.hasPrefix(content, "+js") { return .unsupported(.scriptlet, line) }
        if content.first == B.caret { return .unsupported(.htmlFilter, line) }
        let selector: [UInt8]
        switch SelectorAnalysis.analyze(content) {
        case let .unsupported(reason): return .unsupported(reason, line)
        case let .css(s): selector = s
        }
        guard let domains = DomainParsing.parse(b[0..<prefixEnd], separator: B.comma) else { return .unsupported(.invalidPattern, line) }
        let filter = HideFilter(selector: String(decoding: selector, as: UTF8.self), isException: isException, domains: domains)
        return .hide(filter, line)
    }
}

// MARK: Netzwerkfilter

enum Network {
    static func parse(_ b: [UInt8], _ line: SourceLine) -> ParsedLine {
        var start = 0
        var isException = false
        if b.count >= 2, b[0] == B.at, b[1] == B.at { isException = true; start = 2 }

        var patternEnd = b.count
        var options: ArraySlice<UInt8>?
        var k = b.count - 1
        while k >= start {
            if b[k] == B.dollar, OptionParsing.looksLikeOptions(b, from: k + 1) {
                patternEnd = k
                options = b[(k + 1)...]
                break
            }
            k -= 1
        }
        let pattern = B.trim(b[start..<patternEnd])
        if pattern.isEmpty, options == nil { return .unsupported(.malformed, line) }

        var opts = ParsedOptions()
        if let options {
            switch OptionParsing.parse(options, isException: isException) {
            case let .failed(reason): return .unsupported(reason, line)
            case let .ok(parsed): opts = parsed
            }
        }

        let parsedPattern: Pattern
        switch parsePattern(pattern) {
        case let .failed(reason): return .unsupported(reason, line)
        case let .ok(p): parsedPattern = p
        }
        let filter = NetworkFilter(
            pattern: parsedPattern, isException: isException, types: opts.types, excludedTypes: opts.excludedTypes,
            party: opts.party, domains: opts.domains, pageScope: opts.pageScope, matchCase: opts.matchCase,
            important: opts.important, badfilter: opts.badfilter)
        return .network(filter, line)
    }

    enum PatternResult {
        case ok(Pattern)
        case failed(Reason)
    }

    /// Beginnt das Muster hinter `||` mit einem Host, der offen ist: ein `*` im Namen oder ein Punkt am Ende? Ein Punkt am
    /// Anfang oder zwei Punkte hintereinander können nie treffen und bleiben ungültig.
    static func isOpenHost(_ host: ArraySlice<UInt8>, next: UInt8?) -> Bool {
        if host.isEmpty { return next == B.star }
        guard host.first != B.dot else { return false }
        var previousDot = false
        for c in host { if c == B.dot { if previousDot { return false }; previousDot = true } else { previousDot = false } }
        if next == B.star { return true }
        return host.last == B.dot && next == nil
    }

    static func parsePattern(_ p: ArraySlice<UInt8>) -> PatternResult {
        if p.isEmpty { return .ok(.plain("*")) }
        if p.count >= 2, p.first == B.slash, p.last == B.slash {
            let body = p.dropFirst().dropLast()
            if body.isEmpty { return .failed(.malformed) }
            return .ok(.regex(B.string(body)))
        }
        if B.hasPrefix(p, "||") {
            var i = p.startIndex + 2
            while i < p.endIndex, DomainParsing.isHostByte(p[i]) { i += 1 }
            let host = p[(p.startIndex + 2)..<i]
            let rest = p[i...]
            // `||a-*.b^` und `||203.0.`: kein fester Host, aber als Muster ausdrückbar. Bleibt unverändert `plain`, samt `||`.
            if isOpenHost(host, next: rest.first) { return .ok(.plain(B.string(p))) }
            guard DomainParsing.isValidHost(host) else { return .failed(.invalidPattern) }
            if let c = rest.first {
                guard c == B.caret || c == B.slash || c == B.colon || c == B.question || c == B.pipe else { return .failed(.invalidPattern) }
                if B.hasPrefix(rest, "://") { return .failed(.invalidPattern) }
            }
            return .ok(.host(B.lowered(host), path: B.string(rest)))
        }
        return .ok(.plain(B.string(p)))
    }
}
