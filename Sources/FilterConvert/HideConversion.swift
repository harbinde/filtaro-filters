import FilterModel
import SafariRules

/// Für welche Websites eine Seitenausnahme (`$document`, `$elemhide`, `$generichide`, `$specifichide`) gilt.
enum PageTarget {
    case domains([DomainForm])
    /// Mit Pfad: als Bedingung auf die Adresse der Hauptseite. Nie im `url-filter`, weil Ausblendregeln auch bei jedem Bild
    /// und Skript der Seite auslösen und die Ausnahme dort dann fehlte.
    case urls([String])

    static func of(_ filter: NetworkFilter, _ table: inout DomainTable) -> PageTarget? {
        guard filter.domains.exclude.isEmpty, let include = table.forms(filter.domains.include),
              case let .ok(pattern) = PatternTranslation.translate(filter.pattern, limits: .standard) else { return nil }
        if pattern.matchesEverything || pattern.filters.allSatisfy({ ["^http://", "^https://", "^http"].contains($0) }) {
            return include.isEmpty ? nil : .domains(include)
        }
        guard case let .host(_, path) = filter.pattern, let host = pattern.host else {
            return include.isEmpty ? .urls(pattern.filters) : nil
        }
        let form = DomainForm(name: host, wildcardTLD: false)
        if !include.isEmpty, !include.contains(where: { $0.covers(form) }) { return nil }
        return ["", "^", "^*", "/", "/*"].contains(path) && table.domain(host) != nil ? .domains([form]) : .urls(pattern.filters)
    }
}

/// Verrechnet `#@#`, prüft die Selektoren und bündelt die Ausblendregeln einer Quelle.
struct HideConversion {
    struct Line {
        let index: Int
        let filter: HideFilter
        /// Der Selektor, wie er in der Regel steht (verschachteltes `:has()` umgeschrieben).
        let selector: String
    }

    private(set) var genericHide: [Rule] = []
    private(set) var genericHideConditional: [Rule] = []
    private(set) var siteHide: [Rule] = []
    private(set) var fates: [(index: Int, fate: Fate)] = []
    private(set) var unsupported: [(index: Int, reason: Reason)] = []
    private(set) var notes: [ConverterNote: Int] = [:]

    /// `lines`: nur Ausblendregeln, ohne `#@#`, mit gültigem Selektor.
    init(_ lines: [Line], exceptions: HideExceptions, limits: BundleLimits, table: inout DomainTable) throws {
        var generic: [String: Set<Scope>] = [:]
        var genericSeen: Set<GenericKey> = []
        var site: [String: SiteEntry] = [:]
        // Ein allgemeiner Selektor ohne `~` macht jede Fassung mit `~` überflüssig.
        let unconditional = Set(lines.filter { $0.filter.domains.isEmpty }.map(\.filter.selector))

        for line in lines {
            let original = line.filter.selector
            guard let include = table.forms(line.filter.domains.include), let exclude = table.forms(line.filter.domains.exclude) else {
                unsupported.append((line.index, .invalidPattern))
                continue
            }
            if exceptions.everywhere.contains(original) { fates.append((line.index, .applied)); continue }
            let excepted = exceptions.onDomains[original] ?? []

            if include.isEmpty {
                if !exclude.isEmpty, unconditional.contains(original) { fates.append((line.index, .covered)); continue }
                let scope = table.excluding(exclude + excepted)
                let new = genericSeen.insert(GenericKey(selector: line.selector, scope: scope)).inserted
                generic[line.selector, default: []].insert(scope)
                fates.append((line.index, new ? .converted : .duplicate))
                continue
            }

            // `#@#` auf a.com gilt auch für sub.a.com. Bei `sub.a.com,~a.com##…` gewinnt dagegen die genauere Angabe.
            let removed = excepted + exceptions.specific
            var kept = false, added = false
            for domain in include {
                if exclude.contains(domain) || removed.contains(where: { $0.covers(domain) }) { continue }
                kept = true
                let holes = table.reduced((exclude + removed).filter { domain.covers($0) })
                if holes.isEmpty {
                    if site[line.selector, default: SiteEntry()].domains.insert(domain).inserted { added = true }
                } else if site[line.selector, default: SiteEntry()].anchored.insert(Anchor(domain: domain, holes: holes)).inserted {
                    added = true
                    notes[.anchoredHides, default: 0] += 1
                }
            }
            fates.append((line.index, !kept ? .applied : (added ? .converted : .duplicate)))
        }

        try buildGeneric(generic, limits, &table)
        try buildSite(site, limits, &table)
    }

    private struct GenericKey: Hashable { let selector: String; let scope: Scope }
    private struct SiteEntry { var domains: Set<DomainForm> = []; var anchored: Set<Anchor> = [] }
    /// «Auf a.com, aber nicht auf sub.a.com.»
    private struct Anchor: Hashable { let domain: DomainForm; let holes: [DomainForm] }

    private mutating func buildGeneric(_ generic: [String: Set<Scope>], _ limits: BundleLimits, _ table: inout DomainTable) throws {
        var byScope: [Scope: [String]] = [:]
        for (selector, scopes) in generic { for scope in scopes { byScope[scope, default: []].append(selector) } }
        for (scope, selectors) in byScope.sorted(by: { $0.key < $1.key }) {
            let condition = try table.condition(scope)
            let rules = try bundle(selectors, limits).map { try Rule(urlFilter: ".*", condition: condition, action: .cssDisplayNone(selector: $0)) }
            if condition == nil { genericHide += rules } else { genericHideConditional += rules }
        }
    }

    private mutating func buildSite(_ site: [String: SiteEntry], _ limits: BundleLimits, _ table: inout DomainTable) throws {
        var byScope: [Scope: [String]] = [:]
        var byAnchor: [Anchor: [String]] = [:]
        for (selector, entry) in site {
            for scope in table.including(Array(entry.domains)) { byScope[scope, default: []].append(selector) }
            for anchor in entry.anchored { byAnchor[anchor, default: []].append(selector) }
        }
        for (scope, selectors) in byScope.sorted(by: { $0.key < $1.key }) {
            let condition = try table.condition(scope)
            siteHide += try bundle(selectors, limits).map { try Rule(urlFilter: ".*", condition: condition, action: .cssDisplayNone(selector: $0)) }
        }
        // Eine Regel hat nur eine Bedingung. Darum steckt die Website im `url-filter`, begrenzt auf ihr Hauptdokument, und
        // die Bedingung ist frei für die Ausnahme. Eine Ausnahmeregel mit `.*` höbe auf der Subdomain alles andere auf.
        let anchors = byAnchor.sorted { ($0.key.domain, $0.key.holes.map(\.urlPattern).joined()) < ($1.key.domain, $1.key.holes.map(\.urlPattern).joined()) }
        for (anchor, selectors) in anchors {
            let condition = try table.condition(table.excluding(anchor.holes))
            siteHide += try bundle(selectors, limits).map {
                try Rule(urlFilter: anchor.domain.urlPattern, resourceTypes: [.topDocument], condition: condition, action: .cssDisplayNone(selector: $0))
            }
        }
    }

    /// Sortiert und in Pakete geteilt. Selektoren mit einer Pseudoklasse, die ein altes Safari vielleicht nicht kennt, bleiben
    /// allein: Ein ungültiger Teil macht die ganze Liste ungültig.
    private mutating func bundle(_ selectors: [String], _ limits: BundleLimits) -> [String] {
        let sorted = selectors.sorted()
        let safe = sorted.filter(SelectorRewrite.usesOnlyKnownPseudos)
        let single = safe.count == sorted.count ? [] : sorted.filter { !SelectorRewrite.usesOnlyKnownPseudos($0) }
        notes[.isolatedSelectors, default: 0] += single.count
        let size = max(1, limits.selectorsPerRule)
        return stride(from: 0, to: safe.count, by: size).map { safe[$0..<min($0 + size, safe.count)].joined(separator: ",") } + single
    }
}
