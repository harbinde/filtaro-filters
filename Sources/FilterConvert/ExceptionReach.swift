import FilterModel
import SafariRules

/// Trifft ein Muster der Filtersyntax eine Adresse? Eigene, von `PatternTranslation` unabhängige Auslegung; die Tests
/// halten beide gegeneinander. Ohne Gross- und Kleinschreibung.
enum PatternMatcher {
    static func matches(_ pattern: [UInt8], _ url: [UInt8]) -> Bool {
        let pipe = UInt8(ascii: "|")
        var p = pattern[...]
        var atEnd = false
        if p.count > 1 || p.first != pipe, p.last == pipe, !(p.count == 2 && p.first == pipe) { atEnd = true; p = p.dropLast() }
        if p.count >= 2, p[p.startIndex] == pipe, p[p.startIndex + 1] == pipe {
            p = p.dropFirst(2)
            guard let scheme = url.firstRange(of: "://".utf8)?.upperBound else { return false }
            let hostEnd = url[scheme...].firstIndex { $0 == UInt8(ascii: "/") || $0 == UInt8(ascii: ":") } ?? url.count
            if match(p, url, scheme, atEnd) { return true }
            for i in scheme..<hostEnd where url[i] == UInt8(ascii: ".") && match(p, url, i + 1, atEnd) { return true }
            return false
        }
        if p.first == pipe { return match(p.dropFirst(), url, 0, atEnd) }
        for i in 0...url.count where match(p, url, i, atEnd) { return true }
        return false
    }

    static func isSeparator(_ c: UInt8) -> Bool {
        !((c >= 48 && c <= 57) || ((c | 0x20) >= 97 && (c | 0x20) <= 122) || c == UInt8(ascii: "_") || c == UInt8(ascii: ".")
            || c == UInt8(ascii: "%") || c == UInt8(ascii: "-"))
    }

    /// Muster ab `start`. `*` mit Rücksprung zum letzten Stern.
    private static func match(_ p: ArraySlice<UInt8>, _ url: [UInt8], _ start: Int, _ atEnd: Bool) -> Bool {
        var i = p.startIndex, j = start
        var star: (p: Int, u: Int)?
        while true {
            if i == p.endIndex {
                if !atEnd || j == url.count { return true }
            } else if p[i] == UInt8(ascii: "*") {
                star = (i + 1, j); i += 1
                continue
            } else if j < url.count {
                let hit = p[i] == UInt8(ascii: "^") ? isSeparator(url[j]) : lower(p[i]) == lower(url[j])
                if hit { i += 1; j += 1; continue }
            } else if p[i] == UInt8(ascii: "^") {
                i += 1  // Das Ende der Adresse zählt als Trenner.
                continue
            }
            guard let s = star, s.u < url.count else { return false }
            star = (s.p, s.u + 1)
            i = s.p; j = s.u + 1
        }
    }

    private static func lower(_ c: UInt8) -> UInt8 { c >= 65 && c <= 90 ? c | 0x20 : c }
}

/// Was in einer Extension gesperrt ist. Damit lässt sich sagen, ob eine Ausnahme aus einer anderen Liste dort etwas aufhebt.
struct BlockIndex: Sendable {
    /// Sperre ohne festen Host. `include`: nur auf diesen Websites.
    private struct Hostless: Sendable { let pattern: [UInt8]; let types: TypeMask; let include: [DomainForm] }

    private var hosts: [String: TypeMask] = [:]
    private var parents: [String: TypeMask] = [:]
    private var hostlessTypes: TypeMask = []
    private var byToken: [UInt32: [Hostless]] = [:]
    private var withoutToken: [Hostless] = []
    private var regexes: [(filter: URLFilterAutomaton, types: TypeMask, include: [DomainForm])] = []

    mutating func add(_ filter: NetworkFilter, limits: BundleLimits, _ table: inout DomainTable) {
        guard !filter.isException, !filter.badfilter else { return }
        let types = TypeMask.of(filter)
        let include = table.forms(filter.domains.include) ?? []
        if include.isEmpty, case .host = filter.pattern {} else { hostlessTypes.formUnion(types) }
        switch filter.pattern {
        case let .host(name, _):
            guard let host = DomainForm.ascii(name) else { return }
            if hosts[host]?.isSuperset(of: types) == true { return }
            hosts[host, default: []].formUnion(types)
            for parent in DomainTable.parents(of: host) { parents[parent, default: []].formUnion(types) }
        case let .plain(text):
            let entry = Hostless(pattern: Array(text.lowercased().utf8), types: types, include: include)
            if let token = Self.token(of: entry.pattern) { byToken[token, default: []].append(entry) } else { withoutToken.append(entry) }
        case let .regex(text):
            for f in RegexTranslation.translate(text, maxAlternatives: limits.regexAlternatives) ?? [] { if let a = URLFilterAutomaton(f) { regexes.append((a, types, include)) } }
        }
    }

    enum Reach {
        case yes
        /// Könnte nur Sperren aufheben, die keinen Host nennen oder nur auf einzelnen Websites gelten.
        case unlikely
        case no
    }

    func reach(of pattern: Pattern, types: TypeMask, include: [DomainForm]) -> Reach {
        guard case let .host(name, path) = pattern, let host = DomainForm.ascii(name) else {
            return hosts.isEmpty && hostlessTypes.isEmpty ? .no : .yes
        }
        func meets(_ mask: TypeMask?) -> Bool { mask.map { !$0.isDisjoint(with: types) } ?? false }
        if meets(hosts[host]) || meets(parents[host]) || DomainTable.parents(of: host).contains(where: { meets(hosts[$0]) }) { return .yes }
        guard !hostlessTypes.isDisjoint(with: types) else { return .no }
        var url = Array("https://\(host)".utf8)
        for (i, c) in path.lowercased().utf8.enumerated() {
            switch c {
            case UInt8(ascii: "^"): url.append(UInt8(ascii: "/"))
            case UInt8(ascii: "*"): if i > 0 { url.append(UInt8(ascii: "x")) }
            case UInt8(ascii: "|"): break
            default: url.append(c)
            }
        }
        if path.isEmpty || path == "*" { url.append(UInt8(ascii: "/")) }
        switch blocked(url, types, include) {
        case .yes: return .yes
        case .unlikely: return .unlikely
        case .no: return ["", "^", "^*", "/"].contains(path) ? .unlikely : .no
        }
    }

    /// Trifft eine Sperre ohne Host die Adresse? Gilt sie nur auf bestimmten Websites, muss die Ausnahme eine davon nennen,
    /// sonst ginge wegen einer einzigen Zeile wie `*$script,domain=…` jede Ausnahme in jede Extension.
    private func blocked(_ url: [UInt8], _ types: TypeMask, _ include: [DomainForm]) -> Reach {
        var best = Reach.no
        func check(_ t: TypeMask, _ sites: [DomainForm], _ hit: () -> Bool) -> Bool {
            guard !t.isDisjoint(with: types) else { return false }
            let sameSite = sites.isEmpty || sites.contains { s in include.contains { s.covers($0) || $0.covers(s) } }
            if !sameSite, best == .unlikely { return false }
            guard hit() else { return false }
            if sameSite { return true }
            best = .unlikely
            return false
        }
        if withoutToken.contains(where: { e in check(e.types, e.include) { PatternMatcher.matches(e.pattern, url) } }) { return .yes }
        if url.count >= 4 {
            var seen: Set<UInt32> = []
            for i in 0...(url.count - 4) {
                let token = Self.token(url, i)
                guard seen.insert(token).inserted, let candidates = byToken[token] else { continue }
                if candidates.contains(where: { e in check(e.types, e.include) { PatternMatcher.matches(e.pattern, url) } }) { return .yes }
            }
        }
        if regexes.contains(where: { r in check(r.types, r.include) { r.filter.matches(url) } }) { return .yes }
        return best
    }

    private static func token(_ s: [UInt8], _ i: Int) -> UInt32 {
        UInt32(s[i]) << 24 | UInt32(s[i + 1]) << 16 | UInt32(s[i + 2]) << 8 | UInt32(s[i + 3])
    }

    /// Vier aufeinanderfolgende wörtliche Zeichen des Musters. Kommen sie in der Adresse nicht vor, trifft es sicher nicht.
    private static func token(of pattern: [UInt8]) -> UInt32? {
        guard pattern.count >= 4 else { return nil }
        for i in 0...(pattern.count - 4) where !pattern[i..<(i + 4)].contains(where: { "*^|".utf8.contains($0) || $0 >= 0x80 }) {
            return token(pattern, i)
        }
        return nil
    }
}

/// Was eine Quelle über die anderen wissen muss: `#@#` gilt über alle Listen, und eine Ausnahme wandert nur dorthin, wo
/// sie etwas aufhebt.
public struct ConversionContext: Sendable {
    var hideExceptions = HideExceptions()
    var blocks: [ContentBlockerExtension: BlockIndex] = [:]
    /// Quellen, die eingeflossen sind.
    var sources: Set<SourceID> = []
    /// Alle Selektoren aus Ausblendregeln, nur für die Zählung der `#@#` ohne Gegenstück.
    var hiddenSelectors: Set<String> = []
    /// Hosts aus Ausnahmen mit `$popup`, dazu alle übergeordneten.
    private var popupExceptions: Set<String> = [], popupExceptionParents: Set<String> = []

    public init() {}

    /// Erlaubt eine Liste neue Fenster zu diesem Host, einem übergeordneten oder einem untergeordneten?
    func allowsPopups(of host: String) -> Bool {
        popupExceptionParents.contains(host) || ([host] + DomainTable.parents(of: host)).contains(where: popupExceptions.contains)
    }

    /// `true`: Alle Listen sind bekannt, ein Ziel ohne Eintrag in `blocks` hat also keine Sperren.
    private(set) var isComplete = false

    /// Alle Quellen des Laufs.
    public init(_ inputs: [ConverterInput]) {
        for input in inputs { add(input) }
        isComplete = true
    }

    mutating func add(_ input: ConverterInput) {
        var table = DomainTable()
        sources.insert(input.plan.source)
        for line in input.lines {
            switch line {
            case let .hide(filter, _):
                if filter.isException { hideExceptions.add(filter, &table) } else { hiddenSelectors.insert(filter.selector) }
            case let .network(filter, _):
                if filter.pageScope.contains(.specifichide) { hideExceptions.addSpecificHide(filter, &table) }
                if filter.isException, !filter.badfilter, TypeMask.of(filter).contains(.popup), case let .host(name, _) = filter.pattern,
                   let host = DomainForm.ascii(name) {
                    popupExceptions.insert(host)
                    popupExceptionParents.formUnion(DomainTable.parents(of: host))
                }
                blocks[input.plan.home, default: BlockIndex()].add(filter, limits: input.plan.limits, &table)
            case .ignored, .unsupported: break
            }
        }
    }
}

/// `#@#` und `$specifichide` aus allen Listen.
struct HideExceptions: Sendable {
    /// `#@#sel`: Der Selektor gilt nirgends.
    var everywhere: Set<String> = []
    /// `a.com#@#sel`
    var onDomains: [String: [DomainForm]] = [:]
    /// `@@||a.com^$specifichide`: keine Ausblendregel, die für diese Website geschrieben ist.
    var specific: [DomainForm] = []

    /// `false`: mit `~a#@#sel` können wir nichts anfangen (kommt in den Listen nicht vor).
    @discardableResult
    mutating func add(_ filter: HideFilter, _ table: inout DomainTable) -> Bool {
        guard filter.domains.exclude.isEmpty else { return false }
        if filter.domains.include.isEmpty { everywhere.insert(filter.selector); return true }
        guard let forms = table.forms(filter.domains.include) else { return false }
        onDomains[filter.selector, default: []] += forms
        return true
    }

    @discardableResult
    mutating func addSpecificHide(_ filter: NetworkFilter, _ table: inout DomainTable) -> Bool {
        guard case let .domains(forms)? = PageTarget.of(filter, &table) else { return false }
        specific += forms
        return true
    }
}
