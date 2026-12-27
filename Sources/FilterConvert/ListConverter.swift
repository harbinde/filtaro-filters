import FilterModel
import SafariRules

/// Der Umwandler: zerlegte Zeilen einer Quelle werden Teile mit Safari-Regeln.
///
/// Ablauf: bereinigen, Ausnahmen verrechnen, Selektoren prüfen, bündeln, ordnen. Jede Zeile
/// bekommt genau ein Schicksal. Was nicht geht, ist gezählt und benannt, nie still weggelassen.
///
/// `context` kennt die übrigen Listen. Ohne ihn gilt nur das eigene `#@#`, und jede Netzwerk-Ausnahme geht an jedes Ziel,
/// weil sich nicht prüfen lässt, was sie dort aufhebt. `convertAll` füllt ihn selbst.
public struct ListConverter: FilterConverting {
    public let settings: ConverterSettings
    public let context: ConversionContext

    public init(settings: ConverterSettings = .standard, context: ConversionContext = ConversionContext()) {
        self.settings = settings
        self.context = context
    }

    public func convert(_ lines: [ParsedLine], plan: ExtensionPlan) async throws -> Conversion {
        try await convertDetailed(ConverterInput(lines: lines, plan: plan)).conversion
    }

    /// Alle Quellen zusammen, in der Reihenfolge der Eingabe.
    public static func convertAll(_ inputs: [ConverterInput], settings: ConverterSettings = .standard) async throws -> [DetailedConversion] {
        let converter = ListConverter(settings: settings, context: ConversionContext(inputs))
        var out: [DetailedConversion] = []
        for input in inputs { out.append(try await converter.convertDetailed(input)) }
        return out
    }

    public func convertDetailed(_ input: ConverterInput) async throws -> DetailedConversion {
        var context = context
        if !context.sources.contains(input.plan.source) { context.add(input) }
        let selectors = try await Self.prepareSelectors(input)
        var run = Run(input: input, settings: settings, context: context)
        try run.convertHides(selectors)
        try run.convertNetwork()
        return try run.finish()
    }

    // MARK: Selektoren

    struct Selectors {
        /// Selektor der Zeile → Selektor der Regel. Fehlt er, ist er ungültig.
        var usable: [String: String] = [:]
        var notes: [ConverterNote: Int] = [:]
    }

    /// Umschreiben, Struktur prüfen, dann in der WKWebView. Muss vor dem Bündeln geschehen: In einer Liste reisst ein
    /// ungültiger Selektor alle anderen mit.
    static func prepareSelectors(_ input: ConverterInput) async throws -> Selectors {
        var out = Selectors()
        var seen: Set<String> = []
        for line in input.lines {
            guard case let .hide(filter, _) = line, !filter.isException, seen.insert(filter.selector).inserted else { continue }
            guard let flat = SelectorRewrite.flattenNestedHas(filter.selector) else { out.notes[.nestedHasRejected, default: 0] += 1; continue }
            guard (try? Rule.hide(selector: flat)) != nil else { continue }
            if flat != filter.selector { out.notes[.nestedHasRewritten, default: 0] += 1 }
            out.usable[filter.selector] = flat
        }
        if let verifier = input.plan.selectorVerifier, !out.usable.isEmpty {
            let invalid = try await verifier.invalid(in: Set(out.usable.values).sorted())
            out.usable = out.usable.filter { !invalid.contains($0.value) }
        }
        return out
    }
}

/// Ein Lauf über eine Quelle.
private struct Run {
    let input: ConverterInput
    let settings: ConverterSettings
    let context: ConversionContext
    let home: ContentBlockerExtension
    let hideHome: ContentBlockerExtension
    private let openLinkParents: Set<String>

    private var table = DomainTable()
    private var fates: [Fate?]
    private var reasonCounts: [Reason: Int] = [:]
    private var samples: [Reason: [SourceLine]] = [:]
    private var notes: [ConverterNote: Int] = [:]
    private var groups: [Slot: RuleGroups] = [:]
    private var needsClosing: Set<Slot> = []

    /// Eine Extension und der wievielte Netzwerkteil davon.
    struct Slot: Hashable, Comparable {
        let blocker: ContentBlockerExtension
        let part: Int
        static func < (a: Self, b: Self) -> Bool { (a.blocker.rawValue, a.part) < (b.blocker.rawValue, b.part) }
    }

    init(input: ConverterInput, settings: ConverterSettings, context: ConversionContext) {
        self.input = input
        self.settings = settings
        self.context = context
        home = input.plan.home
        hideHome = settings.hideHome[input.plan.home] ?? input.plan.home
        openLinkParents = Set(settings.openLinkHosts.flatMap(DomainTable.parents))
        fates = Array(repeating: nil, count: input.lines.count)
    }

    // MARK: Buchführung

    private mutating func set(_ index: Int, _ fate: Fate) throws {
        guard fates[index] == nil else { throw ConverterError.internalInconsistency("Zeile \(input.lines[index].line.number) hat zwei Schicksale") }
        fates[index] = fate
    }

    private mutating func reject(_ index: Int, _ reason: Reason, fate: Fate = .unsupported) throws {
        try set(index, fate)
        reasonCounts[reason, default: 0] += 1
        if samples[reason, default: []].count < 20 { samples[reason, default: []].append(input.lines[index].line) }
    }

    private func slots(_ blocker: ContentBlockerExtension) -> [Slot] {
        (0..<settings.parts(of: blocker)).map { Slot(blocker: blocker, part: $0) }
    }

    private mutating func edit(_ slot: Slot, _ change: (inout RuleGroups) throws -> Void) rethrows {
        var g = groups[slot] ?? RuleGroups()
        try change(&g)
        groups[slot] = g
    }

    // MARK: Ausblenden

    mutating func convertHides(_ selectors: ListConverter.Selectors) throws {
        for (note, n) in selectors.notes { notes[note, default: 0] += n }
        var lines: [HideConversion.Line] = []
        for (index, line) in input.lines.enumerated() {
            guard case let .hide(filter, _) = line else { continue }
            if filter.isException {
                var probe = HideExceptions()
                guard probe.add(filter, &table) else { try reject(index, .invalidPattern); continue }
                if !context.hiddenSelectors.contains(filter.selector) { notes[.exceptionsWithoutCounterpart, default: 0] += 1 }
                try set(index, .applied)
            } else if let selector = selectors.usable[filter.selector] {
                lines.append(HideConversion.Line(index: index, filter: filter, selector: selector))
            } else {
                try reject(index, .invalidSelector, fate: .invalidSelector)
            }
        }
        guard !lines.isEmpty else { return }
        if settings.networkOnly.contains(hideHome) { throw ConverterError.hideRulesInNetworkOnlyExtension(hideHome) }

        let result = try HideConversion(lines, exceptions: context.hideExceptions, limits: input.plan.limits, table: &table)
        for (index, fate) in result.fates { try set(index, fate) }
        for (index, reason) in result.unsupported { try reject(index, reason) }
        for (note, n) in result.notes { notes[note, default: 0] += n }
        edit(Slot(blocker: hideHome, part: 0)) {
            $0.genericHide += result.genericHide
            $0.genericHideConditional += result.genericHideConditional
            $0.siteHide += result.siteHide
        }
    }

    // MARK: Netzwerk

    mutating func convertNetwork() throws {
        var blocks: [NetworkLine] = []
        var exceptions: [(line: NetworkLine, pattern: Pattern)] = []
        var pages = PageExceptions()

        var cancelled: Set<NetworkFilter> = []
        for case let .network(filter, _) in input.lines where filter.badfilter { cancelled.insert(Self.canonical(filter)) }
        var seen: Set<NetworkFilter> = []

        for (index, line) in input.lines.enumerated() {
            guard case let .network(filter, _) = line else {
                switch line {
                case .ignored: try set(index, .ignored)
                case let .unsupported(reason, _): try reject(index, reason)
                case .hide, .network: break
                }
                continue
            }
            let key = Self.canonical(filter)
            if filter.badfilter || cancelled.contains(key) { try set(index, .cancelledByBadfilter); continue }
            if !seen.insert(key).inserted { try set(index, .duplicate); continue }

            switch translate(filter, index: index) {
            case let .failure(rejection): try reject(index, rejection.reason)
            case let .success(translated):
                if TypeMask.dropsTypes(filter) { notes[.droppedTypes, default: 0] += 1 }
                if filter.isException {
                    let page = filter.pageScope.isEmpty ? nil : PageTarget.of(filter, &table)
                    if page == nil, translated.types.isEmpty { try reject(index, .invalidPattern); continue }
                    if let page { pages.add(page, filter.pageScope) }
                    if !translated.types.isEmpty { exceptions.append((translated, filter.pattern)) }
                    let onlySpecific = translated.types.isEmpty && filter.pageScope == [.specifichide]
                    try set(index, onlySpecific ? .applied : .converted)
                } else {
                    blocks.append(translated)
                }
            }
        }

        let lifts = try convertBlocks(try removeCovered(blocks))
        try convertExceptions(exceptions, lifts)
        try convertPages(pages)
    }

    /// Gleiche Wirkung, gleicher Wert: Reihenfolge und Wiederholung in `domain=` zählen nicht.
    private static func canonical(_ filter: NetworkFilter) -> NetworkFilter {
        var f = filter
        f.badfilter = false
        if f.domains.include.count > 1 { f.domains.include = Array(Set(f.domains.include)).sorted() }
        if f.domains.exclude.count > 1 { f.domains.exclude = Array(Set(f.domains.exclude)).sorted() }
        return f
    }

    private struct Rejection: Error { let reason: Reason }

    private mutating func translate(_ filter: NetworkFilter, index: Int) -> Result<NetworkLine, Rejection> {
        let pattern: TranslatedPattern
        switch PatternTranslation.translate(filter.pattern, limits: input.plan.limits) {
        case let .failed(reason): return .failure(Rejection(reason: reason))
        case let .ok(p): pattern = p
        }
        guard var include = table.forms(filter.domains.include), var exclude = table.forms(filter.domains.exclude) else {
            return .failure(Rejection(reason: .invalidPattern))
        }
        if !include.isEmpty {
            // `a.com|~a.com` ist leer. Sonst zählt nur, was innerhalb einer genannten Domain liegt.
            include.removeAll(where: exclude.contains)
            if include.isEmpty { return .failure(Rejection(reason: .malformed)) }
            exclude = exclude.filter { e in include.contains { $0.covers(e) } }
        }
        include = table.reduced(include)
        exclude = table.reduced(exclude)

        var types = TypeMask.of(filter)
        // Eine reine Domainliste sperrt Websites, eine einzige Regel für alle.
        if input.plan.format != .abp { types = .document }
        if types.isEmpty, filter.pageScope.isEmpty { return .failure(Rejection(reason: .malformed)) }
        // Ein Muster, das alles trifft, ohne Website, Partei oder Typ: Das würde das ganze Netz sperren oder freigeben.
        if pattern.matchesEverything, include.isEmpty, filter.party == nil, types.isSuperset(of: .subresources) {
            return .failure(Rejection(reason: .invalidPattern))
        }
        // Für «auf a.com, aber nicht auf sub.a.com» braucht es eine zweite Regel, die die erste aufhebt. Bei Ausnahmen und bei
        // `$important` gibt es keine Stelle dafür.
        if !include.isEmpty, !exclude.isEmpty, filter.isException || filter.important {
            return .failure(Rejection(reason: .unsupportedOption("domain=a|~sub.a")))
        }
        return .success(NetworkLine(
            index: index, pattern: pattern, types: types, party: filter.party, include: include, exclude: exclude,
            matchCase: filter.matchCase, important: filter.important))
    }

    private mutating func removeCovered(_ blocks: [NetworkLine]) throws -> [NetworkLine] {
        var wholeHosts: [String: [NetworkLine]] = [:]
        for b in blocks where b.pattern.isWholeHost { wholeHosts[b.pattern.host!, default: []].append(b) }
        var out: [NetworkLine] = []
        out.reserveCapacity(blocks.count)
        for b in blocks {
            if let host = b.pattern.host {
                let covered = ([host] + DomainTable.parents(of: host)).contains { name in
                    wholeHosts[name]?.contains { a in
                        a.index != b.index && a.covers(b) && !(a.index > b.index && b.covers(a) && b.pattern.host == a.pattern.host)
                    } ?? false
                }
                if covered { try set(b.index, .covered); continue }
            }
            try set(b.index, .converted)
            out.append(b)
        }
        return out
    }

    /// Der Host einer `$popup`-Sperre, wenn Safari zusätzlich seine Seiten sperren soll.
    ///
    /// Safari prüft `popup` nur bei `window.open`, mit der Adresse, die dort steht. Ein Link mit `target=_blank`, ein leeres
    /// Fenster mit nachgereichter Adresse und jede Weiterleitung kommen als `top-document` an, und zwar gegenüber sich selbst als
    /// eigene Partei (gemessen in `PopupTests`). Dort hilft nur eine Sperre der Seite selbst. Sie trifft auch, wer den Host von
    /// Hand öffnet, darum nur für Hosts, von denen schon jede Unterressource gesperrt ist: Ihre Seiten sind ohnehin
    /// unbrauchbar. Bei `window.open` bleibt es, wenn irgendeine Liste eine `$popup`-Ausnahme zum Host nennt, weil `top-document` die
    /// öffnende Seite nicht kennt, und wenn über den Host gewöhnliche Links laufen (`ConverterSettings.openLinkHosts`).
    private mutating func popupDocumentHost(_ b: NetworkLine, _ fullyBlocked: Set<String>) -> String? {
        guard b.types.contains(.popup), !b.types.contains(.document), !b.important, b.party != .firstParty,
              b.include.isEmpty, b.exclude.isEmpty, b.pattern.isWholeHost, let host = b.pattern.host, table.domain(host) != nil,
              ([host] + DomainTable.parents(of: host)).contains(where: fullyBlocked.contains),
              !openLinkParents.contains(host), !([host] + DomainTable.parents(of: host)).contains(where: settings.openLinkHosts.contains),
              !context.allowsPopups(of: host) else { return nil }
        return host
    }

    /// Schreibt die Sperren der Heimat. Rückgabe: Aufhebungen für `domain=a|~sub.a`, je Netzwerkteil.
    private mutating func convertBlocks(_ blocks: [NetworkLine]) throws -> [Int: TriggerBundle] {
        let parts = settings.parts(of: home)
        let isNetworkOnly = settings.networkOnly.contains(home)
        var normal = Array(repeating: TriggerBundle(), count: parts)
        var important = normal, documents = normal
        var documentHosts = Array(repeating: [String](), count: parts)
        var lifts: [Int: TriggerBundle] = [:]
        // Hosts, von denen ohnehin alles gesperrt ist, auch auf ihrer eigenen Seite.
        let fullyBlocked = Set(blocks.lazy.filter {
            $0.pattern.isWholeHost && $0.types.isSuperset(of: .subresources) && $0.party == nil && $0.include.isEmpty && $0.exclude.isEmpty
        }.compactMap(\.pattern.host))

        for b in blocks {
            let part = parts == 1 ? 0 : b.pattern.host.map { Self.stableHash(DomainForm.registrable($0), modulo: parts) } ?? 0
            if b.types.contains(.document), !b.important {
                if b.pattern.isWholeHost, b.party == nil, b.include.isEmpty, b.exclude.isEmpty, let host = b.pattern.host, table.domain(host) != nil {
                    documentHosts[part].append(host)
                } else {
                    documents[part].add(b, types: .document, &table)
                }
            }
            if let host = popupDocumentHost(b, fullyBlocked) {
                documentHosts[part].append(host)
                notes[.popupsAsDocuments, default: 0] += 1
            }
            if b.important { important[part].add(b, types: b.types, &table) } else { normal[part].add(b, types: b.types.subtracting(.document), &table) }
            if !b.include.isEmpty, !b.exclude.isEmpty {
                notes[.liftedSubdomains, default: 0] += 1
                let lift = NetworkLine(index: b.index, pattern: b.pattern, types: b.types, party: b.party, include: b.exclude, exclude: [],
                                       matchCase: b.matchCase, important: false)
                lifts[part, default: TriggerBundle()].add(lift, types: b.types, &table)
            }
        }

        for part in 0..<parts {
            let slot = Slot(blocker: home, part: part)
            var g = groups[slot] ?? RuleGroups()
            for t in normal[part].triggers(table) {
                if t.types.contains(.popup) {
                    // Hinter der Abschlussregel, mit Typen. So wird aus `||host^` und `||host^$popup` eine Regel.
                    g.documentBlocks.append(try TriggerBundle.rule(t, action: .block, &table))
                } else {
                    // Ohne Typ würde die Regel den Besuch der Website sperren, mit `third-party` noch jedes `window.open`
                    // von einer fremden Seite (gemessen). Die Abschlussregel verhindert beides, ist aber nur in einer
                    // Extension ohne Ausblendregeln erlaubt. In den anderen stehen die Typen darum immer in der Regel.
                    let untyped = isNetworkOnly && t.types == .subresources
                    if untyped { needsClosing.insert(slot) }
                    g.network.append(try TriggerBundle.rule(t, untyped: untyped, action: .block, &table))
                }
            }
            notes[.mergedPopups, default: 0] += normal[part].mergedPopups
            let hosts = table.reduced(documentHosts[part].map { DomainForm(name: $0, wildcardTLD: false) }).map(\.name)
            if hosts.count > 1 {
                g.documentBlocks.append(try Rule(urlFilter: ".*", resourceTypes: [.topDocument], condition: try table.condition(.ifDomain(hosts)), action: .block))
            } else if let host = hosts.first {
                let filter = PatternTranslation.hostPrefix + PatternTranslation.escaped(Array(host.utf8)[...]) + PatternTranslation.hostEnd
                g.documentBlocks.append(try Rule(urlFilter: filter, resourceTypes: [.topDocument], action: .block))
            }
            for t in documents[part].triggers(table) { g.documentBlocks.append(try TriggerBundle.rule(t, action: .block, &table)) }
            for t in important[part].triggers(table) { g.importantBlocks.append(try TriggerBundle.rule(t, action: .block, &table)) }
            groups[slot] = g
        }
        return lifts
    }

    private mutating func convertExceptions(_ exceptions: [(line: NetworkLine, pattern: Pattern)], _ lifts: [Int: TriggerBundle]) throws {
        var targets = Set(input.plan.exceptionTargets)
        if hideHome != home { targets.insert(hideHome) }
        targets.remove(home)
        for blocker in [home] + targets.sorted(by: { $0.rawValue < $1.rawValue }) {
            var bundle = TriggerBundle()
            for (line, pattern) in exceptions {
                if blocker != home, context.isComplete {
                    switch context.blocks[blocker]?.reach(of: pattern, types: line.types, include: line.include) ?? .no {
                    case .yes: break
                    case .unlikely: notes[.exceptionsNotCopied, default: 0] += 1; continue
                    case .no: continue
                    }
                }
                if blocker != home { notes[.copiedExceptions, default: 0] += 1 }
                bundle.add(line, types: line.types, &table)
            }
            // Immer mit Typen: Ohne Typ träfe die Ausnahme auch das Hauptdokument, höbe dort in einer gemischten Extension die
            // Ausblendregeln auf und in einer Netzwerk-Extension die Sperren für `$document` und `$popup`.
            let rules = try bundle.triggers(table).map { try TriggerBundle.rule($0, action: .ignorePreviousRules, &table) }
            for slot in slots(blocker) where !rules.isEmpty { edit(slot) { $0.networkExceptions += rules } }
        }
        for (part, bundle) in lifts.sorted(by: { $0.key < $1.key }) {
            let rules = try bundle.triggers(table).map { try TriggerBundle.rule($0, action: .ignorePreviousRules, &table) }
            edit(Slot(blocker: home, part: part)) { $0.networkExceptions += rules }
        }
    }

    /// Seitenausnahmen: je Art höchstens eine Regel für alle Websites und eine für alle Adressen.
    private struct PageExceptions {
        var domains: [PageScope: Set<String>] = [:]
        var urls: [PageScope: Set<String>] = [:]

        mutating func add(_ target: PageTarget, _ scopes: Set<PageScope>) {
            for scope in scopes where scope != .specifichide {
                switch target {
                case let .domains(forms):
                    domains[scope, default: []].formUnion(forms.filter { !$0.wildcardTLD && $0.name.contains(".") }.map(\.name))
                    urls[scope, default: []].formUnion(forms.filter { $0.wildcardTLD || !$0.name.contains(".") }.map(\.urlPattern))
                case let .urls(patterns): urls[scope, default: []].formUnion(patterns)
                }
            }
        }
    }

    private mutating func convertPages(_ pages: PageExceptions) throws {
        func rules(_ scope: PageScope, _ table: inout DomainTable) throws -> [Rule] {
            var scopes = table.including((pages.domains[scope] ?? []).map { DomainForm(name: $0, wildcardTLD: false) })
            if let urls = pages.urls[scope], !urls.isEmpty { scopes.append(.ifURL(urls.sorted())) }
            return try scopes.map { try Rule(urlFilter: ".*", condition: try table.condition($0), action: .ignorePreviousRules) }
        }
        let hideTargets = Set([hideHome] + input.plan.hideExceptionTargets).subtracting(settings.networkOnly)
        let generic = try rules(.generichide, &table), all = try rules(.elemhide, &table), document = try rules(.document, &table)
        for blocker in hideTargets where !(generic.isEmpty && all.isEmpty) {
            edit(Slot(blocker: blocker, part: 0)) { $0.genericHideExceptions += generic; $0.allHideExceptions += all }
        }
        guard !document.isEmpty else { return }
        for blocker in Set([home, hideHome] + input.plan.exceptionTargets + input.plan.hideExceptionTargets) {
            for slot in slots(blocker) { edit(slot) { $0.networkExceptions += document } }
        }
    }

    // MARK: Abschluss

    func finish() throws -> DetailedConversion {
        let settled = fates.compactMap { $0 }
        guard settled.count == input.lines.count else { throw ConverterError.unbalanced(lines: input.lines.count, fates: settled.count) }
        var counts: [Fate: Int] = [:]
        for fate in settled { counts[fate, default: 0] += 1 }

        let parts = groups.sorted { $0.key < $1.key }.compactMap { slot, g -> RulePart? in
            guard g != RuleGroups() else { return nil }
            let base = PartID(source: input.plan.source, extension: slot.blocker)
            return RulePart(
                id: slot.part == 0 ? base : PartID(rawValue: "\(base.rawValue)-\(slot.part + 1)"), source: input.plan.source, blocker: slot.blocker,
                isExceptionCopy: slot.blocker != home && slot.blocker != hideHome, groups: g, needsDocumentClosingRule: needsClosing.contains(slot))
        }
        let conversion = Conversion(parts: parts, fates: counts, samples: samples, lineCount: input.lines.count, reasonCounts: reasonCounts)
        guard conversion.isBalanced else { throw ConverterError.unbalanced(lines: input.lines.count, fates: settled.count) }
        return DetailedConversion(conversion: conversion, notes: notes.filter { $0.value > 0 }, lineFates: settled)
    }

    /// FNV-1a. Swifts eigener Hash wechselt bei jedem Lauf.
    private static func stableHash(_ s: String, modulo: Int) -> Int {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 0x100_0000_01b3 }
        return Int(h % UInt64(modulo))
    }
}
