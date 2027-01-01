import FilterModel
import Foundation
import SafariRules

/// Schreibt fertige Regeln so um, dass Safari sie schneller baut. **Die Wirkung bleibt gleich**, nur die Schreibweise ändert sich.
///
/// WebKit macht aus jedem Eintrag von `if-domain` das Muster `[a-z][a-z+.-]*:\/\/([^/]*\.)*host[:/]`, ohne Anker am Anfang und ohne Rücksicht auf Gross und Klein
/// (`ContentExtensionParser.cpp`, `getDomainList`). Beides kostet beim Bauen das Mehrfache. Dasselbe als `if-top-url`, am Anfang verankert und mit fester
/// Kleinschreibung (Schema und Host schreibt WebKit in jeder Adresse klein), braucht für die Betrugsliste mit 109'000 Domains weniger als die Hälfte der Zeit.
/// Reine Host-Sperren (`||host^`) gewinnen rund 15 %.
///
/// Ein Unterschied, gewollt: `if-domain` trifft auch Seiten, die eine gelistete Adresse nur im Link tragen (`https://gut.example/?u=https://boese.example/`). Mit
/// dem Anker nicht mehr.
///
/// **Jede Regel wird länger**, darum gibt es ein Ziel je Datei der App (`zielBytes`). Passt alles, wird alles umgeschrieben. Sonst nur, was am meisten Zeit je Byte
/// bringt: zuerst die Ausblendregeln je Website, dann die grossen Listen, so weit der Platz reicht (eine Liste darf dafür in zwei Regeln zerfallen). Wachsen die
/// Listen, wird so nach und nach weniger umgeschrieben, und kein Lauf scheitert daran.
public struct Schreibweise: Sendable {
    /// So gross darf eine Datei der App mit allen Teilen durch das Umschreiben werden.
    public var zielBytes: Int
    /// Ab so vielen Domains zählt eine Regel als grosse Liste.
    public var grosseListe: Int
    /// Quellen, deren grosse Listen als letzte an die Reihe kommen, weil ihre Kategorie ab Werk aus ist.
    public var zuletzt: Set<SourceID>

    public init(zielBytes: Int = 11_000_000, grosseListe: Int = 500, zuletzt: Set<SourceID> = []) {
        self.zielBytes = zielBytes
        self.grosseListe = grosseListe
        self.zuletzt = zuletzt
    }

    public static let standard = Schreibweise()

    /// Was aus einer Datei der App wurde, für den Bericht.
    public struct Datei: Sendable, Equatable {
        public let name: String
        public let bytesVorher: Int
        public let bytesNachher: Int
        /// Alles umgeschrieben. Falsch: nur, was Platz hatte.
        public let ganz: Bool
        /// Domains grosser Listen, die für das Umschreiben keinen Platz mehr hatten.
        public let domainsOhnePlatz: Int
    }

    /// Die Datei der App, in die ein Teil kommt. Die Fächer Cookies, Störelemente, Social, Betrug und Eigenes ergeben dort zusammen «Protection».
    public static func dateiname(_ teil: PartID) -> String? {
        guard let at = teil.rawValue.lastIndex(of: "@") else { return nil }
        let fach = String(teil.rawValue[teil.rawValue.index(after: at)...])
        return ["cookies", "annoyances", "social", "security", "custom"].contains(fach) ? "protection" : fach
    }

    /// Schreibt die Teile um. Reihenfolge, Kennungen und Gruppen bleiben. `fest`: Diese Teile belegen Platz, werden aber nicht angefasst (sie stehen so schon
    /// veröffentlicht).
    public func anwenden(_ teile: [RulePart], fest: Set<PartID> = []) throws -> (teile: [RulePart], dateien: [Datei]) {
        var nachDatei: [String: [Int]] = [:]
        for (i, t) in teile.enumerated() { nachDatei[Self.dateiname(t.id) ?? t.id.rawValue, default: []].append(i) }
        var neu = teile
        var dateien: [Datei] = []
        for name in nachDatei.keys.sorted() {
            let stellen = nachDatei[name]!
            func groesse(_ liste: [RulePart]) throws -> Int { try liste.reduce(0) { try $0 + PartFile.data($1).count } }
            let vorher = stellen.map { teile[$0] }, bytesVorher = try groesse(vorher)
            // 1. alles; 2. alles ausser den grossen Listen, die warten können; 3. nur die Ausblendregeln, ohne feste Kleinschreibung (0,6 MB weniger bei fast gleicher Zeit
            // je Domain); 4. nichts. Der erste Weg, der Platz hat, gilt. Was dann noch frei ist, bekommen die grossen Listen.
            let wege: [(RulePart) throws -> RulePart] = [
                { try $0.umgeschrieben { [try Self.voll($0)] } },
                { t in try t.umgeschrieben { r in [try zuletzt.contains(t.source) && istGross(r) ? r : Self.voll(r)] } },
                { try $0.umgeschrieben { [try Self.istAusblendung($0) ? Self.bedingung($0, klein: false) : $0] } },
                { $0 },
            ]
            var nachher = vorher, bytes = bytesVorher, ganz = false, ohnePlatz = 0
            for (nummer, weg) in wege.enumerated() {
                let versuch = try vorher.map { fest.contains($0.id) ? $0 : try weg($0) }, gross = try groesse(versuch)
                guard gross <= zielBytes || nummer == wege.count - 1 else { continue }
                (nachher, bytes, ganz) = (versuch, gross, nummer == 0)
                break
            }
            if !ganz {
                var platz = max(0, zielBytes - bytes)
                for k in nachher.indices.sorted(by: { reihe(nachher[$0]) < reihe(nachher[$1]) }) where !fest.contains(nachher[k].id) {
                    nachher[k] = try nachher[k].umgeschrieben { regel in
                        guard istGross(regel), case .ifDomain(let domains)? = regel.condition else { return [regel] }
                        let (regeln, rest) = try Self.grosse(regel, domains, platz: &platz)
                        ohnePlatz += rest
                        return regeln
                    }
                }
                bytes = try groesse(nachher)
            }
            for (k, i) in stellen.enumerated() { neu[i] = nachher[k] }
            dateien.append(Datei(name: name, bytesVorher: bytesVorher, bytesNachher: bytes, ganz: ganz, domainsOhnePlatz: ohnePlatz))
        }
        return (neu, dateien)
    }

    private func istGross(_ r: Rule) -> Bool { if !Self.istAusblendung(r), case .ifDomain(let d)? = r.condition { d.count >= grosseListe } else { false } }
    private func reihe(_ t: RulePart) -> String { (zuletzt.contains(t.source) ? "1" : "0") + t.id.rawValue }

    // MARK: Eine Regel

    /// Vorspann der Muster für die Adresse der Hauptseite: das Schema. Kurz, weil er in jeder Domain steht. Ohne den Doppelpunkt träfe er auch `data:,//host/`.
    static let seite = "^[^/]+://"
    /// Beliebig viele Unterdomains. `([^/]*\.)?` trifft dasselbe wie WebKits `([^/]*\.)*`: `[^/]*` enthält den Punkt schon.
    static let unterdomains = #"([^/]*\.)?"#
    static let hostAlt = #"^[^:]+://([^/:]+\.)?"#
    static let hostNeu = #"^[a-z]+://([^/:]+\.)?"#
    static let hostEnde = "[/:]"

    static func istAusblendung(_ r: Rule) -> Bool { if case .cssDisplayNone = r.action { true } else { false } }

    static func muster(_ d: Domain) -> String { seite + (d.includeSubdomains ? unterdomains : "") + d.host.replacingOccurrences(of: ".", with: #"\."#) + "[:/]" }

    /// Alles, was geht: Bedingung und reine Host-Sperre, beide mit fester Kleinschreibung.
    static func voll(_ r: Rule) throws -> Rule { try host(bedingung(r, klein: true)) }

    static func bedingung(_ r: Rule, klein: Bool) throws -> Rule {
        let neu: Condition
        switch r.condition {
        case .ifDomain(let d)?: neu = .ifTopURL(d.map(muster))
        case .unlessDomain(let d)?: neu = .unlessTopURL(d.map(muster))
        default: return r
        }
        return try Rule(urlFilter: r.urlFilter, urlFilterIsCaseSensitive: r.urlFilterIsCaseSensitive, resourceTypes: r.resourceTypes, loadTypes: r.loadTypes,
                        loadContexts: r.loadContexts, condition: neu, topURLFilterIsCaseSensitive: klein, action: r.action)
    }

    static func istHostzeichen(_ b: UInt8) -> Bool { (97...122).contains(b) || (48...57).contains(b) || b == 45 || b == 46 || b == 92 }

    /// `||host^` und nichts anderes: Schema, Unterdomains, Host, Ende. Nur Zeichen, die WebKit klein schreibt.
    static func host(_ r: Rule) throws -> Rule {
        guard !r.urlFilterIsCaseSensitive, r.urlFilter.hasPrefix(hostAlt), r.urlFilter.hasSuffix(hostEnde) else { return r }
        let name = r.urlFilter.dropFirst(hostAlt.count).dropLast(hostEnde.count)
        guard !name.isEmpty, name.utf8.allSatisfy(istHostzeichen) else { return r }
        return try Rule(urlFilter: hostNeu + name + hostEnde, urlFilterIsCaseSensitive: true, resourceTypes: r.resourceTypes, loadTypes: r.loadTypes,
                        loadContexts: r.loadContexts, condition: r.condition, topURLFilterIsCaseSensitive: r.topURLFilterIsCaseSensitive, action: r.action)
    }

    /// Eine grosse Liste: so viele Domains, wie Platz haben, in der neuen Schreibweise, der Rest in einer zweiten Regel wie bisher. Beide sperren dasselbe.
    static func grosse(_ r: Rule, _ domains: [Domain], platz: inout Int) throws -> (regeln: [Rule], rest: Int) {
        // Gezählt in Bytes der Datei: Jeder Backslash steht dort doppelt.
        func mehr(_ d: Domain) -> Int { muster(d).utf8.reduce(0) { $0 + ($1 == 92 ? 2 : 1) } - d.safariValue.utf8.count }
        var frei = platz - 400 // der Kopf einer zweiten Regel, das Feld für die Kleinschreibung
        var n = 0
        while n < domains.count, mehr(domains[n]) <= frei { frei -= mehr(domains[n]); n += 1 }
        guard n > 0 else { return ([r], domains.count) }
        platz = frei
        func mit(_ d: ArraySlice<Domain>) throws -> Rule {
            try Rule(urlFilter: r.urlFilter, urlFilterIsCaseSensitive: r.urlFilterIsCaseSensitive, resourceTypes: r.resourceTypes, loadTypes: r.loadTypes,
                     loadContexts: r.loadContexts, condition: .ifDomain(Array(d)), action: r.action)
        }
        return ([try bedingung(mit(domains[..<n]), klein: true)] + (n < domains.count ? [try mit(domains[n...])] : []), domains.count - n)
    }

    // MARK: Zurück

    /// Die Regel in der alten Schreibweise. Die Pipeline vergleicht damit vor jeder Ausgabe, dass nichts verloren ging (`pruefe`).
    static func zurueck(_ r: Rule) throws -> Rule {
        func domain(_ m: String) throws -> Domain {
            guard m.hasPrefix(seite), m.hasSuffix("[:/]") else { throw ConverterError.internalInconsistency("Muster \(m)") }
            var kern = String(m.dropFirst(seite.count).dropLast(4)), sub = false
            if kern.hasPrefix(unterdomains) { kern.removeFirst(unterdomains.count); sub = true }
            return try Domain(kern.replacingOccurrences(of: #"\."#, with: "."), includeSubdomains: sub)
        }
        var condition = r.condition, klein = r.topURLFilterIsCaseSensitive
        switch r.condition {
        case .ifTopURL(let m)? where m.allSatisfy { $0.hasPrefix(seite) }: condition = .ifDomain(try m.map(domain)); klein = false
        case .unlessTopURL(let m)? where m.allSatisfy { $0.hasPrefix(seite) }: condition = .unlessDomain(try m.map(domain)); klein = false
        default: break
        }
        var filter = r.urlFilter, filterKlein = r.urlFilterIsCaseSensitive
        if filterKlein, filter.hasPrefix(hostNeu), filter.hasSuffix(hostEnde) { filter = hostAlt + filter.dropFirst(hostNeu.count); filterKlein = false }
        return try Rule(urlFilter: filter, urlFilterIsCaseSensitive: filterKlein, resourceTypes: r.resourceTypes, loadTypes: r.loadTypes, loadContexts: r.loadContexts,
                        condition: condition, topURLFilterIsCaseSensitive: klein, action: r.action)
    }

    /// Wirft, wenn sich aus den neuen Teilen nicht genau die alten zurückgewinnen lassen: jede Regel, an ihrem Platz, mit denselben Domains.
    public static func pruefe(_ neu: [RulePart], gegen alt: [RulePart]) throws {
        guard neu.map(\.id) == alt.map(\.id) else { throw ConverterError.internalInconsistency("Schreibweise: andere Teile") }
        for (n, a) in zip(neu, alt) {
            // Zwei Hälften einer geteilten Liste stehen hintereinander und unterscheiden sich nur in den Domains.
            let zurueckgewonnen = try n.umgeschrieben { [try zurueck($0)] }
            for (g, h) in zip(zurueckgewonnen.groups.listen, a.groups.listen) {
                var i = 0
                for soll in h {
                    guard i < g.count else { throw ConverterError.internalInconsistency("Schreibweise: Regel fehlt in \(a.id.rawValue): \(soll.summary)") }
                    var ist = g[i]
                    i += 1
                    if ist != soll, case .ifDomain(let vorn)? = ist.condition, i < g.count, case .ifDomain(let hinten)? = g[i].condition {
                        ist = try Rule(urlFilter: ist.urlFilter, urlFilterIsCaseSensitive: ist.urlFilterIsCaseSensitive, resourceTypes: ist.resourceTypes, loadTypes: ist.loadTypes,
                                       loadContexts: ist.loadContexts, condition: .ifDomain(vorn + hinten), action: ist.action)
                        i += 1
                    }
                    guard ist == soll else { throw ConverterError.internalInconsistency("Schreibweise ändert eine Regel in \(a.id.rawValue): \(soll.summary)") }
                }
                guard i == g.count else { throw ConverterError.internalInconsistency("Schreibweise: Regel zu viel in \(a.id.rawValue)") }
            }
        }
    }
}

extension Rule {
    /// Der Host von `||host^`, in beiden Schreibweisen. `nil`: Die Regel trifft etwas anderes als einen ganzen Host.
    public var ganzerHost: String? {
        guard urlFilter.hasSuffix(Schreibweise.hostEnde), let vorn = [Schreibweise.hostAlt, Schreibweise.hostNeu].first(where: urlFilter.hasPrefix) else { return nil }
        let name = urlFilter.dropFirst(vorn.count).dropLast(Schreibweise.hostEnde.count)
        guard !name.isEmpty, name.utf8.allSatisfy(Schreibweise.istHostzeichen) else { return nil }
        return name.replacingOccurrences(of: #"\."#, with: ".")
    }
}

extension RuleGroups {
    var listen: [[Rule]] {
        [genericHide, genericHideConditional, genericHideExceptions, siteHide, allHideExceptions, network, documentBlocks, networkExceptions, importantBlocks, customExceptions]
    }
}

extension RulePart {
    /// Dieselben Gruppen, jede Regel durch eine oder mehrere ersetzt.
    func umgeschrieben(_ f: (Rule) throws -> [Rule]) throws -> RulePart {
        var g = groups
        g.genericHide = try g.genericHide.flatMap(f)
        g.genericHideConditional = try g.genericHideConditional.flatMap(f)
        g.genericHideExceptions = try g.genericHideExceptions.flatMap(f)
        g.siteHide = try g.siteHide.flatMap(f)
        g.allHideExceptions = try g.allHideExceptions.flatMap(f)
        g.network = try g.network.flatMap(f)
        g.documentBlocks = try g.documentBlocks.flatMap(f)
        g.networkExceptions = try g.networkExceptions.flatMap(f)
        g.importantBlocks = try g.importantBlocks.flatMap(f)
        g.customExceptions = try g.customExceptions.flatMap(f)
        return RulePart(id: id, source: source, blocker: blocker, isExceptionCopy: isExceptionCopy, groups: g, needsDocumentClosingRule: needsDocumentClosingRule)
    }
}
