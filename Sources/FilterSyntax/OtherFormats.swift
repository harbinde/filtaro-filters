import FilterModel

/// Hosts-Datei: `0.0.0.0 host` (oder `127.0.0.1 host`), Kommentare mit `#`. Daraus wird `||host^` ohne Optionen.
/// Einträge für den eigenen Rechner (`localhost` …) sind `ignored`. Mehrere Hosts in einer Zeile gehen nicht
/// (eine Zeile ist ein Filter) und sind `malformed`.
public struct HostsFilterParser: FilterParsing {
    public init() {}

    static let localNames: Set<String> = [
        "localhost", "localhost.localdomain", "local", "broadcasthost", "ip6-localhost", "ip6-loopback",
        "ip6-localnet", "ip6-mcastprefix", "ip6-allnodes", "ip6-allrouters", "ip6-allhosts", "0.0.0.0",
    ]

    public func parse(_ line: SourceLine) -> ParsedLine {
        var bytes = Array(line.text.utf8)
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { bytes.removeFirst(3) }
        if bytes.count > ABPFilterParser.maxLineBytes { return .unsupported(.malformed, line) }
        var body = bytes[...]
        if let h = body.firstIndex(of: B.hash) { body = body[..<h] }
        let tokens = body.split(whereSeparator: B.isSpace)
        guard !tokens.isEmpty else { return .ignored(line) }
        if tokens[0].first == B.bang { return .ignored(line) }
        var hosts = tokens[...]
        if tokens.count >= 2, Self.looksLikeAddress(tokens[0]) { hosts = tokens.dropFirst() }
        let candidates = hosts.filter { !Self.localNames.contains(B.lowered($0)) }
        if candidates.isEmpty { return .ignored(line) }
        guard candidates.count == 1, let host = candidates.first else { return .unsupported(.malformed, line) }
        guard DomainParsing.isValidHost(host) else { return .unsupported(.invalidPattern, line) }
        return .network(NetworkFilter(pattern: .host(B.lowered(host), path: "^")), line)
    }

    static func looksLikeAddress(_ t: ArraySlice<UInt8>) -> Bool {
        var colon = false
        for c in t {
            if c == B.colon { colon = true } else if !(B.isDigit(c) || c == B.dot || (c | 0x20) >= 0x61 && (c | 0x20) <= 0x66) { return false }
        }
        return colon || (t.contains(B.dot) && t.allSatisfy { B.isDigit($0) || $0 == B.dot })
    }
}

/// Eine Domain je Zeile. Kommentare mit `#`, `!` oder `//`.
public struct DomainListFilterParser: FilterParsing {
    public init() {}

    public func parse(_ line: SourceLine) -> ParsedLine {
        var bytes = Array(line.text.utf8)
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { bytes.removeFirst(3) }
        if bytes.count > ABPFilterParser.maxLineBytes { return .unsupported(.malformed, line) }
        var body = B.trim(bytes[...])
        if let h = body.firstIndex(of: B.hash) { body = B.trim(body[..<h]) }
        if body.isEmpty || body.first == B.bang || B.hasPrefix(body, "//") { return .ignored(line) }
        guard !body.contains(where: B.isSpace) else { return .unsupported(.malformed, line) }
        guard DomainParsing.isValidHost(body) else { return .unsupported(.invalidPattern, line) }
        return .network(NetworkFilter(pattern: .host(B.lowered(body), path: "^")), line)
    }
}
