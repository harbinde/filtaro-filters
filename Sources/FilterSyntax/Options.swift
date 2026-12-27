import FilterModel

/// Die Optionen hinter dem `$` einer Netzwerkzeile.
struct ParsedOptions {
    var types: Set<FilterType>?
    var excludedTypes: Set<FilterType> = []
    var party: Party?
    var domains: DomainScope = .any
    var pageScope: Set<PageScope> = []
    var matchCase = false
    var important = false
    var badfilter = false
}

enum OptionParsing {
    static let typeNames: [String: FilterType] = [
        "script": .script, "image": .image, "stylesheet": .stylesheet, "css": .stylesheet,
        "subdocument": .subdocument, "frame": .subdocument, "xmlhttprequest": .xmlhttprequest, "xhr": .xmlhttprequest,
        "font": .font, "media": .media, "ping": .ping, "beacon": .ping, "websocket": .websocket, "other": .other,
        "popup": .popup, "object": .object, "object-subrequest": .object, "webrtc": .webrtc, "webbundle": .webbundle,
    ]
    /// Typen, die Safari nicht kennt.
    static let typesWithoutSafari: Set<FilterType> = [.object, .webrtc, .webbundle]
    static let pageScopeNames: [String: PageScope] = [
        "elemhide": .elemhide, "ehide": .elemhide, "generichide": .generichide, "ghide": .generichide,
        "specifichide": .specifichide, "shide": .specifichide,
    ]
    /// Bekannte Optionen, die Safari nicht kann.
    static let unsupported: Set<String> = [
        "csp", "rewrite", "redirect", "redirect-rule", "removeparam", "queryprune", "header", "addheader", "replace",
        "permissions", "sitekey", "genericblock", "denyallow", "to", "method", "ctag", "cname", "strict1p", "strict3p",
        "inline-script", "inline-font", "empty", "mp4", "all", "noop", "_", "stealth", "urlblock", "content", "jsinject",
        "extension", "network", "app", "hls", "jsonprune", "xmlprune", "popunder", "webrtc-only", "elemhide-only",
    ]

    /// Steht ab `p` eine Option (`~`, Name aus Buchstaben, Ziffern, `-`, `_`, dann Ende, `,` oder `=`)? Damit erkennt
    /// der Zerleger das `$` der Optionen und unterscheidet es von einem `$` im Muster (`/x$/`, `||a.com/$`).
    static func looksLikeOptions(_ b: [UInt8], from p: Int) -> Bool {
        var i = p
        if i < b.count, b[i] == B.tilde { i += 1 }
        let nameStart = i
        while i < b.count, B.isAlnum(b[i]) || b[i] == B.minus || b[i] == B.underscore { i += 1 }
        if i == nameStart { return false }
        while i < b.count, b[i] == B.space { i += 1 }
        return i == b.count || b[i] == B.comma || b[i] == B.equals
    }

    private static func hasNameShape(_ t: ArraySlice<UInt8>) -> Bool {
        var i = t.startIndex
        if i < t.endIndex, t[i] == B.tilde { i += 1 }
        let start = i
        while i < t.endIndex, B.isAlnum(t[i]) || t[i] == B.minus || t[i] == B.underscore { i += 1 }
        return i > start && (i == t.endIndex || t[i] == B.equals)
    }

    /// Teilt bei `,`, aber nicht bei `\,`. Ein Teil ohne Optionsnamen gehört zum Wert der vorigen Option
    /// (`csp=a b, c d`), sonst ist er selbst eine (unbekannte) Option.
    static func tokens(_ s: ArraySlice<UInt8>) -> [ArraySlice<UInt8>] {
        var raw: [ArraySlice<UInt8>] = []
        var start = s.startIndex
        var i = s.startIndex
        while i < s.endIndex {
            if s[i] == B.backslash { i += 2; continue }
            if s[i] == B.comma { raw.append(s[start..<i]); start = i + 1 }
            i += 1
        }
        raw.append(s[start..<min(i, s.endIndex)])
        var out: [ArraySlice<UInt8>] = []
        for t in raw {
            let trimmed = B.trim(t)
            if trimmed.isEmpty { continue }
            if !hasNameShape(trimmed), let last = out.last, last.contains(B.equals) {
                // Der Teil gehörte zum Wert der vorigen Option.
                out[out.count - 1] = out[out.count - 1] + [B.comma] + trimmed
            } else {
                out.append(trimmed)
            }
        }
        return out
    }

    /// `nil` im Fehlerfall steht für «kein Fehler», darum ein eigener Rückgabetyp.
    enum Result {
        case ok(ParsedOptions)
        case failed(Reason)
    }

    static func parse(_ s: ArraySlice<UInt8>, isException: Bool) -> Result {
        var o = ParsedOptions()
        for token in tokens(s) {
            var t = token
            var negated = false
            if t.first == B.tilde { negated = true; t = t.dropFirst() }
            var value: ArraySlice<UInt8>?
            if let eq = t.firstIndex(of: B.equals) {
                value = t[(eq + 1)...]
                t = t[..<eq]
            }
            let name = B.lowered(t)

            if let type = typeNames[name] {
                if negated { o.excludedTypes.insert(type) } else { o.types = (o.types ?? []).union([type]) }
                continue
            }
            switch name {
            case "document", "doc":
                if negated { o.excludedTypes.insert(.document) } else if isException { o.pageScope.insert(.document) } else {
                    o.types = (o.types ?? []).union([.document])
                }
            case "third-party", "3p", "first-party", "1p":
                let wantsThird = name == "third-party" || name == "3p"
                let party: Party = wantsThird != negated ? .thirdParty : .firstParty
                if let existing = o.party, existing != party { return .failed(.malformed) }
                o.party = party
            case "domain", "from":
                guard !negated, let v = value, let scope = DomainParsing.parse(v, separator: B.pipe) else {
                    return .failed(value == nil || negated ? .malformed : .invalidPattern)
                }
                if scope.isEmpty { return .failed(.malformed) }
                o.domains = DomainScope(include: o.domains.include + scope.include, exclude: o.domains.exclude + scope.exclude)
            case "match-case", "important", "badfilter":
                if negated { return .failed(.unknownOption("~" + name)) }
                switch name {
                case "match-case": o.matchCase = true
                case "important": o.important = true
                default: o.badfilter = true
                }
            default:
                if let scope = pageScopeNames[name] {
                    if negated || !isException { return .failed(.unsupportedOption(name)) }
                    o.pageScope.insert(scope)
                } else if unsupported.contains(name) {
                    return .failed(.unsupportedOption(name))
                } else {
                    return .failed(.unknownOption(name))
                }
            }
        }
        if let types = o.types, !types.isDisjoint(with: o.excludedTypes) { return .failed(.malformed) }
        if let types = o.types, !types.isEmpty, types.isSubset(of: typesWithoutSafari), let first = types.min() {
            return .failed(.unsupportedTypeOnly(first))
        }
        return .ok(o)
    }
}
