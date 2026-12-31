import CryptoKit
import Foundation

/// Das fertige Ergebnis für eine Extension.
public struct BuiltRuleFile: Sendable, Equatable {
    /// Kompaktes JSON ohne Leerraum, bei gleicher Eingabe Byte für Byte gleich.
    public let data: Data
    /// SHA-256 der Datei, 64 Zeichen klein geschrieben.
    public let sha256: String
    public let ruleCount: Int
    public let matchAllConditionalRuleCount: Int
    public var byteCount: Int { data.count }
    /// `true`, wenn nichts aktiv war und die Leerregel geliefert wird.
    public let isEmptyRule: Bool
}

/// Baut die Regeldatei einer Content-Blocker-Extension.
public struct RuleBuilder: Sendable {
    public let blocker: ContentBlockerExtension
    public let budget: RuleBudget

    public init(blocker: ContentBlockerExtension, budget: RuleBudget = .standard) {
        self.blocker = blocker
        self.budget = budget
    }

    /// Prüft die Gruppen, setzt sie in der verbindlichen Reihenfolge zusammen, prüft das Budget und schreibt das JSON.
    /// Wirft `RuleError`. Kürzt nie.
    public func build(_ groups: RuleGroups) throws -> BuiltRuleFile {
        try check(groups)

        if groups.hasNoRules {
            let data = EmptyRule.data
            return BuiltRuleFile(data: data, sha256: Self.hex(SHA256.hash(data: data)), ruleCount: 1,
                                 matchAllConditionalRuleCount: 0, isEmptyRule: true)
        }

        let pause = Self.pauseRule(groups)
        let closing = groups.documentClosingRule ? [Self.documentClosingRule] : []
        let sequence: [[Rule]] = [
            groups.genericHide, groups.genericHideConditional, groups.genericHideExceptions, groups.siteHide,
            groups.allHideExceptions, groups.network, closing, groups.documentBlocks,
            groups.networkExceptions, groups.importantBlocks, groups.customExceptions, pause.map { [$0] } ?? [],
        ]

        var count = 0
        var matchAll = 0
        var estimate = 2
        for part in sequence {
            count += part.count
            for rule in part {
                if rule.isMatchAllConditional { matchAll += 1 }
                estimate += 90 + rule.urlFilter.utf8.count
            }
        }

        var writer = JSONWriter(capacity: estimate)
        writer.byte("[")
        var first = true
        for part in sequence {
            for rule in part {
                if first { first = false } else { writer.byte(",") }
                writer.rule(rule)
            }
        }
        writer.byte("]")
        let data = Data(writer.bytes)

        let overBytes = budget.maxBytes.map { data.count > $0 } ?? false
        if count > budget.totalRules || matchAll > budget.maxMatchAllConditionalRules || overBytes {
            throw RuleError.budgetExceeded(
                blocker: blocker, rules: count, matchAllConditionalRules: matchAll, bytes: data.count,
                limitRules: budget.totalRules, limitMatchAllConditionalRules: budget.maxMatchAllConditionalRules,
                limitBytes: budget.maxBytes
            )
        }
        return BuiltRuleFile(data: data, sha256: Self.hex(SHA256.hash(data: data)), ruleCount: count,
                             matchAllConditionalRuleCount: matchAll, isEmptyRule: false)
    }

    // MARK: Prüfung

    private func check(_ g: RuleGroups) throws {
        func each(_ name: String, _ rules: [Rule], _ ok: (Rule) -> Bool) throws {
            for rule in rules where !ok(rule) { throw RuleError.wrongGroup(group: name, rule: rule.summary) }
        }
        func isHide(_ r: Rule) -> Bool { if case .cssDisplayNone = r.action { true } else { false } }
        func isIgnore(_ r: Rule) -> Bool { if case .ignorePreviousRules = r.action { true } else { false } }
        func isNetwork(_ r: Rule) -> Bool {
            switch r.action { case .block, .blockCookies, .makeHTTPS: true; default: false }
        }
        try each("genericHide", g.genericHide) { isHide($0) && $0.condition == nil }
        try each("genericHideConditional", g.genericHideConditional) {
            guard isHide($0), let condition = $0.condition else { return false }
            switch condition {
            case .unlessDomain, .unlessTopURL, .unlessFrameURL: return true
            case .ifDomain, .ifTopURL, .ifFrameURL: return false
            }
        }
        try each("siteHide", g.siteHide) { isHide($0) && $0.condition != nil }
        try each("network", g.network, isNetwork)
        // Sperren für `$document` und `$popup`: nur `block`, immer mit Typen, und mindestens einer davon ist Dokument oder
        // Pop-up. Weitere Typen sind erlaubt, damit `||host^` und `||host^$popup` eine Regel werden.
        try each("documentBlocks", g.documentBlocks) {
            guard case .block = $0.action, !$0.resourceTypes.isEmpty else { return false }
            return !$0.resourceTypes.isDisjoint(with: [.topDocument, .document, .popup])
        }
        // Ausnahmen für Ausblendregeln wirken nur, wenn sie `.*` ohne Typbeschränkung auf Dokumente haben.
        // `Rule` lehnt die Beschränkung auf `document` schon beim Anlegen ab; hier steht die zweite Sperre.
        let hideExceptionOK: (Rule) -> Bool = {
            isIgnore($0) && !($0.matchesEverything && !$0.resourceTypes.isEmpty
                && $0.resourceTypes.isSubset(of: [.document, .topDocument, .childDocument]))
        }
        try each("genericHideExceptions", g.genericHideExceptions, hideExceptionOK)
        try each("allHideExceptions", g.allHideExceptions, hideExceptionOK)
        try each("networkExceptions", g.networkExceptions, isIgnore)
        // `$important` steht hinter der Abschlussregel. Ohne Typen würde eine solche Sperre auch die Website selbst treffen.
        try each("importantBlocks", g.importantBlocks) { isNetwork($0) && !$0.resourceTypes.isEmpty }
        try each("customExceptions", g.customExceptions, isIgnore)
    }

    /// Die feste Abschlussregel für Hauptdokumente und Pop-ups. Sie ist als Wert von `Rule` zulässig, weil sie auch
    /// `popup` trifft; auf `document` allein begrenzt würde `Rule` sie ablehnen.
    static let documentClosingRule = Rule(unchecked: ".*", false, [.topDocument, .popup], [], [], nil, .ignorePreviousRules)

    /// Die Pausenregel. Bei «alles pausieren» genügt eine Regel ohne Bedingung.
    static func pauseRule(_ g: RuleGroups) -> Rule? {
        if g.pauseAll {
            return Rule(unchecked: ".*", false, [], [], [], nil, .ignorePreviousRules)
        }
        guard !g.pausedSites.isEmpty else { return nil }
        let domains = Array(Set(g.pausedSites)).sorted()
        return Rule(unchecked: ".*", false, [], [], [], .ifDomain(domains), .ignorePreviousRules)
    }

    private static func hex(_ digest: SHA256.Digest) -> String {
        let table = Array("0123456789abcdef".utf8)
        var out = [UInt8]()
        out.reserveCapacity(64)
        for b in digest { out.append(table[Int(b >> 4)]); out.append(table[Int(b & 15)]) }
        return String(decoding: out, as: UTF8.self)
    }
}

/// Schreibt Regeln als kompaktes JSON mit fester Reihenfolge der Schlüssel.
struct JSONWriter {
    private(set) var bytes: [UInt8] = []

    init(capacity: Int) { bytes.reserveCapacity(capacity) }

    mutating func byte(_ s: Unicode.Scalar) { bytes.append(UInt8(ascii: s)) }

    mutating func raw(_ s: StaticString) {
        s.withUTF8Buffer { bytes.append(contentsOf: $0) }
    }

    mutating func string(_ s: String) {
        bytes.append(UInt8(ascii: "\""))
        for b in s.utf8 {
            switch b {
            case UInt8(ascii: "\""): raw("\\\"")
            case UInt8(ascii: "\\"): raw("\\\\")
            case 0..<32:
                raw("\\u00")
                let hex = Array("0123456789abcdef".utf8)
                bytes.append(hex[Int(b >> 4)]); bytes.append(hex[Int(b & 15)])
            default: bytes.append(b)
            }
        }
        bytes.append(UInt8(ascii: "\""))
    }

    private mutating func stringArray<S: Sequence>(_ items: S) where S.Element == String {
        byte("[")
        var first = true
        for item in items {
            if first { first = false } else { byte(",") }
            string(item)
        }
        byte("]")
    }

    mutating func rule(_ r: Rule) {
        raw("{\"trigger\":{\"url-filter\":")
        string(r.urlFilter)
        if r.urlFilterIsCaseSensitive { raw(",\"url-filter-is-case-sensitive\":true") }
        if !r.resourceTypes.isEmpty { raw(",\"resource-type\":"); stringArray(r.resourceTypes.sorted().map(\.rawValue)) }
        if !r.loadTypes.isEmpty { raw(",\"load-type\":"); stringArray(r.loadTypes.sorted().map(\.rawValue)) }
        if !r.loadContexts.isEmpty { raw(",\"load-context\":"); stringArray(r.loadContexts.sorted().map(\.rawValue)) }
        if let c = r.condition {
            byte(","); string(c.key); byte(":")
            switch c {
            case let .ifDomain(d), let .unlessDomain(d): stringArray(d.lazy.map(\.safariValue))
            case let .ifTopURL(u), let .unlessTopURL(u), let .ifFrameURL(u), let .unlessFrameURL(u): stringArray(u)
            }
            if r.topURLFilterIsCaseSensitive { raw(",\"top-url-filter-is-case-sensitive\":true") }
        }
        raw("},\"action\":{\"type\":")
        string(r.action.typeName)
        if case let .cssDisplayNone(selector) = r.action { raw(",\"selector\":"); string(selector) }
        raw("}}")
    }
}
