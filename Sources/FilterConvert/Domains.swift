import FilterModel
import SafariRules

/// Eine Domain aus `domain=` oder vor `##`, in ASCII.
struct DomainForm: Hashable, Sendable, Comparable {
    let name: String
    /// `google.*`
    let wildcardTLD: Bool

    /// Anfang der Adresse einer Website, für `if-top-url` und verankerte Ausblendregeln.
    var urlPattern: String {
        PatternTranslation.hostPrefix + PatternTranslation.escaped(Array(name.utf8)[...])
            + (wildcardTLD ? Self.anyTLD : "") + PatternTranslation.hostEnd
    }

    /// `com`, `de` oder `co.uk`, `com.tr`: eine Endung, davor höchstens ein kurzer Teil. So trifft `google.*` nicht
    /// `google.werbung.example`.
    static let anyTLD = #"\.([a-z][a-z]?[a-z]?\.)?[a-z0-9-]+"#

    static func < (a: Self, b: Self) -> Bool { (a.name, a.wildcardTLD ? 1 : 0) < (b.name, b.wildcardTLD ? 1 : 0) }

    /// `other` liegt ganz in dieser Domain (gleich oder Subdomain).
    func covers(_ other: DomainForm) -> Bool {
        if !wildcardTLD { return !other.wildcardTLD && Self.isSame(or: name, parentOf: other.name) }
        if other.wildcardTLD { return Self.isSame(or: name, parentOf: other.name) }
        let labels = other.name.split(separator: ".")
        guard labels.count >= 2 else { return false }
        if Self.isSame(or: name, parentOf: labels.dropLast().joined(separator: ".")) { return true }
        return labels.count >= 3 && labels[labels.count - 2].utf8.count <= 3
            && Self.isSame(or: name, parentOf: labels.dropLast(2).joined(separator: "."))
    }

    private static func isSame(or parent: String, parentOf child: String) -> Bool {
        if child == parent { return true }
        let c = child.utf8, p = parent.utf8
        guard c.count > p.count + 1, child.hasSuffix(parent) else { return false }
        return c[c.index(c.endIndex, offsetBy: -(p.count + 1))] == UInt8(ascii: ".")
    }

    /// Host in ASCII. Teile mit Umlaut werden Punycode, ASCII bleibt, wie es ist (auch `_`, das `Domain` ablehnt).
    static func ascii(_ host: String) -> String? {
        if host.utf8.allSatisfy({ $0 < 0x80 }) { return host }
        var labels: [String] = []
        for label in host.split(separator: ".", omittingEmptySubsequences: false) {
            if label.utf8.allSatisfy({ $0 < 0x80 }) { labels.append(String(label)); continue }
            guard let encoded = try? Domain("\(label).example").host else { return nil }
            labels.append(String(encoded.dropLast(".example".count)))
        }
        return labels.joined(separator: ".")
    }

    /// Ungefähre registrierbare Domain, nur um Regeln stabil auf Teile zu verteilen. Ohne die Liste der öffentlichen
    /// Endungen: Vor einer Endung aus zwei Buchstaben zählt ein kurzer Teil (`co.uk`) zur Endung.
    static func registrable(_ host: String) -> String {
        let labels = host.split(separator: ".")
        guard labels.count > 2 else { return host }
        let last = labels[labels.count - 1], second = labels[labels.count - 2]
        let keep = last.utf8.count == 2 && second.utf8.count <= 3 ? 3 : 2
        return labels.suffix(keep).joined(separator: ".")
    }
}

/// Die Bedingung einer Regel als sortierte Texte. `Rule` entsteht erst am Schluss.
enum Scope: Hashable, Sendable {
    case everywhere
    case ifDomain([String])
    case unlessDomain([String])
    case ifURL([String])
    case unlessURL([String])

    var order: Int {
        switch self { case .everywhere: 0; case .ifDomain: 1; case .unlessDomain: 2; case .ifURL: 3; case .unlessURL: 4 }
    }
    var values: [String] {
        switch self { case .everywhere: []; case let .ifDomain(v), let .unlessDomain(v), let .ifURL(v), let .unlessURL(v): v }
    }

    static func < (a: Self, b: Self) -> Bool {
        if a.order != b.order { return a.order < b.order }
        return a.values.lexicographicallyPrecedes(b.values)
    }
}

/// Wandelt Domains und merkt sich das Ergebnis; dieselben Namen kommen tausendfach vor.
struct DomainTable {
    private var forms: [DomainEntry: DomainForm?] = [:]
    private var domains: [String: Domain?] = [:]

    mutating func form(_ entry: DomainEntry) -> DomainForm? {
        if let known = forms[entry] { return known }
        let form = DomainForm.ascii(entry.name).map { DomainForm(name: $0, wildcardTLD: entry.wildcardTLD) }
        forms[entry] = .some(form)
        return form
    }

    mutating func forms(_ entries: [DomainEntry]) -> [DomainForm]? {
        var out: [DomainForm] = []
        out.reserveCapacity(entries.count)
        for e in entries { guard let f = form(e) else { return nil }; out.append(f) }
        return out
    }

    /// Als `Domain` samt Subdomains. `nil`, wenn `if-domain` den Namen nicht fassen kann (`google.*`, `com`, `a_b.com`).
    mutating func domain(_ name: String) -> Domain? {
        if let known = domains[name] { return known }
        let d = try? Domain(name, includeSubdomains: true)
        domains[name] = .some(d)
        return d
    }

    /// `a.b.example.com` → `b.example.com`, `example.com`, `com`.
    static func parents(of name: String) -> [String] {
        var out: [String] = []
        var rest = name[...]
        while let dot = rest.firstIndex(of: ".") {
            rest = rest[rest.index(after: dot)...]
            out.append(String(rest))
        }
        return out
    }

    /// Entfernt Doppeltes und Domains, die in einer anderen der Liste liegen.
    func reduced(_ list: [DomainForm]) -> [DomainForm] {
        if list.count < 2 { return list }
        let unique = Set(list)
        let wildcards = unique.filter(\.wildcardTLD)
        return unique.filter { d in
            if wildcards.contains(where: { $0 != d && $0.covers(d) }) { return false }
            return d.wildcardTLD || !Self.parents(of: d.name).contains { unique.contains(DomainForm(name: $0, wildcardTLD: false)) }
        }.sorted()
    }

    /// «Auf diesen Websites». Gemischte Listen ergeben zwei Bedingungen, eine Regel kann nur eine haben.
    mutating func including(_ list: [DomainForm]) -> [Scope] {
        var plain: [String] = [], urls: [String] = []
        for d in reduced(list) {
            if !d.wildcardTLD, domain(d.name) != nil { plain.append(d.name) } else { urls.append(d.urlPattern) }
        }
        var out: [Scope] = []
        if !plain.isEmpty { out.append(.ifDomain(plain)) }
        if !urls.isEmpty { out.append(.ifURL(urls.sorted())) }
        return out
    }

    /// «Überall ausser auf diesen Websites».
    mutating func excluding(_ list: [DomainForm]) -> Scope {
        let list = reduced(list)
        if list.isEmpty { return .everywhere }
        var plain: [String] = []
        for d in list {
            guard !d.wildcardTLD, domain(d.name) != nil else { return .unlessURL(list.map(\.urlPattern).sorted()) }
            plain.append(d.name)
        }
        return .unlessDomain(plain)
    }

    mutating func condition(_ scope: Scope) throws -> Condition? {
        func list(_ names: [String]) throws -> [Domain] {
            try names.map { name in
                guard let d = domain(name) else { throw ConverterError.internalInconsistency("Domain \(name)") }
                return d
            }.sorted()
        }
        switch scope {
        case .everywhere: return nil
        case let .ifDomain(names): return .ifDomain(try list(names))
        case let .unlessDomain(names): return .unlessDomain(try list(names))
        case let .ifURL(urls): return .ifTopURL(urls)
        case let .unlessURL(urls): return .unlessTopURL(urls)
        }
    }
}
