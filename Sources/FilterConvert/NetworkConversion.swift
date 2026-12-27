import FilterModel
import SafariRules

/// Ressourcentypen als Menge. `other` fasst `csp-report` nicht mit ein.
struct TypeMask: OptionSet, Hashable, Sendable, Comparable {
    let rawValue: UInt16
    static let image = Self(rawValue: 1), style = Self(rawValue: 2), script = Self(rawValue: 4), font = Self(rawValue: 8)
    static let media = Self(rawValue: 16), child = Self(rawValue: 32), svg = Self(rawValue: 64), fetch = Self(rawValue: 128)
    static let ping = Self(rawValue: 256), websocket = Self(rawValue: 512), other = Self(rawValue: 1024)
    static let popup = Self(rawValue: 2048), document = Self(rawValue: 4096)

    /// Alles, was ein Filter ohne Typ trifft: jede Unterressource, aber weder Hauptdokument noch Pop-up.
    static let subresources: Self = [.image, .style, .script, .font, .media, .child, .svg, .fetch, .ping, .websocket, .other]
    private static let raw: Self = [.fetch, .ping, .websocket, .other]

    static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    /// Für Safari. `raw` steht für genau diese vier und spart je Regel 42 Bytes.
    var resourceTypes: Set<ResourceType> {
        var out: Set<ResourceType> = []
        var rest = self
        if isSuperset(of: Self.raw) { out.insert(.raw); rest.subtract(Self.raw) }
        let table: [(Self, ResourceType)] = [
            (.image, .image), (.style, .styleSheet), (.script, .script), (.font, .font), (.media, .media), (.child, .childDocument),
            (.svg, .svgDocument), (.fetch, .fetch), (.ping, .ping), (.websocket, .websocket), (.other, .other),
            (.popup, .popup), (.document, .topDocument),
        ]
        for (mask, type) in table where rest.contains(mask) { out.insert(type) }
        return out
    }

    static func of(_ type: FilterType) -> Self {
        switch type {
        case .script: .script
        case .image: .image
        case .stylesheet: .style
        case .subdocument: .child
        case .xmlhttprequest: .fetch
        case .font: .font
        case .media: .media
        // `$ping` trifft in Safari sowohl `ping` als auch `other`
        case .ping: [.ping, .other]
        case .websocket: .websocket
        case .other: .other
        case .popup: .popup
        case .document: .document
        case .object, .webrtc, .webbundle: []
        }
    }

    /// Typen eines Filters. Ohne Angabe jede Unterressource, bei `~script` alle ausser den genannten.
    static func of(_ filter: NetworkFilter) -> Self {
        var mask: Self
        if let types = filter.types { mask = types.reduce(into: []) { $0.formUnion(of($1)) } } else {
            mask = filter.pageScope.isEmpty ? .subresources : []
        }
        // `~ping` nimmt nur `ping` weg: `other` bleibt, sonst fiele mit `~ping` auch alles aus, was `$other` meint.
        for type in filter.excludedTypes { mask.subtract(type == .ping ? .ping : of(type)) }
        return mask
    }

    static func dropsTypes(_ filter: NetworkFilter) -> Bool {
        !(filter.types ?? []).isDisjoint(with: [.object, .webrtc, .webbundle])
    }
}

/// Eine Netzwerkzeile, so weit übersetzt, dass sie sich vergleichen lässt.
struct NetworkLine {
    let index: Int
    let pattern: TranslatedPattern
    let types: TypeMask
    let party: Party?
    let include: [DomainForm]
    let exclude: [DomainForm]
    let matchCase: Bool
    let important: Bool

    private var hasCondition: Bool { !include.isEmpty || !exclude.isEmpty }

    /// Sperrt diese Zeile schon alles, was `other` sperrt? Nur für ganze Hosts entscheidbar.
    func covers(_ other: NetworkLine) -> Bool {
        guard pattern.isWholeHost, other.types.isSubset(of: types), party == nil || party == other.party,
              important || !other.important else { return false }
        return !hasCondition || (include == other.include && exclude == other.exclude)
    }
}

/// Bündelt Sperren oder Ausnahmen mit gleichem Auslöser: zuerst die Domainlisten vereinen, dann die Typen.
struct TriggerBundle {
    struct Trigger: Hashable {
        let filter: String
        let matchCase: Bool
        let party: Party?
    }

    private struct Typed: Hashable { let trigger: Trigger; let types: TypeMask; let isURL: Bool }
    private struct Placed: Hashable { let trigger: Trigger; let scope: Scope }

    private var lists: [Typed: Set<String>] = [:]
    private var placed: [Placed: TypeMask] = [:]
    private var popupOnly: Set<Placed> = []

    mutating func add(_ line: NetworkLine, types: TypeMask, _ table: inout DomainTable) {
        guard !types.isEmpty else { return }
        for filter in line.pattern.filters {
            let trigger = Trigger(filter: filter, matchCase: line.matchCase, party: line.party)
            for scope in line.include.isEmpty ? [table.excluding(line.exclude)] : table.including(line.include) {
                switch scope {
                case let .ifDomain(v): lists[Typed(trigger: trigger, types: types, isURL: false), default: []].formUnion(v)
                case let .ifURL(v): lists[Typed(trigger: trigger, types: types, isURL: true), default: []].formUnion(v)
                default:
                    let key = Placed(trigger: trigger, scope: scope)
                    placed[key, default: []].formUnion(types)
                    if types == .popup { popupOnly.insert(key) }
                }
            }
        }
    }

    /// Pop-up-Sperren, die in der Regel für denselben Auslöser aufgegangen sind.
    var mergedPopups: Int { popupOnly.count { placed[$0] != .popup } }

    /// Sortiert, damit gleiche Listen gleiche Bytes ergeben.
    func triggers(_ table: DomainTable) -> [(trigger: Trigger, scope: Scope, types: TypeMask)] {
        var all = placed
        for (key, values) in lists {
            let scope: Scope = key.isURL ? .ifURL(values.sorted())
                : .ifDomain(table.reduced(values.map { DomainForm(name: $0, wildcardTLD: false) }).map(\.name))
            all[Placed(trigger: key.trigger, scope: scope), default: []].formUnion(key.types)
        }
        return all.map { (trigger: $0.key.trigger, scope: $0.key.scope, types: $0.value) }.sorted { a, b in
            if a.trigger.filter != b.trigger.filter { return a.trigger.filter < b.trigger.filter }
            if a.trigger.party != b.trigger.party { return (a.trigger.party?.rawValue ?? "") < (b.trigger.party?.rawValue ?? "") }
            if a.trigger.matchCase != b.trigger.matchCase { return b.trigger.matchCase }
            if a.scope != b.scope { return a.scope < b.scope }
            return a.types < b.types
        }
    }

    static func rule(
        _ t: (trigger: Trigger, scope: Scope, types: TypeMask), untyped: Bool = false, action: Action, _ table: inout DomainTable
    ) throws -> Rule {
        let types = untyped ? [] : t.types.resourceTypes
        var filter = t.trigger.filter
        // `.*` nur für Dokumente lehnt das Regelmodell bei Ausnahmen ab, weil es bei Ausblendregeln wirkungslos wäre. Hier geht es
        // um das Netzwerk (`@@*$subdocument,domain=…`), also dasselbe anders geschrieben.
        if filter == ".*", case .ignorePreviousRules = action, types.isSubset(of: [.childDocument, .topDocument]), !types.isEmpty { filter = "^[^:]+:" }
        return try Rule(
            urlFilter: filter, urlFilterIsCaseSensitive: t.trigger.matchCase, resourceTypes: types,
            loadTypes: t.trigger.party.map { [$0 == .thirdParty ? .thirdParty : .firstParty] } ?? [],
            condition: try table.condition(t.scope), action: action)
    }
}
