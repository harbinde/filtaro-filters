/// Ressourcentypen für Safari. Die Reihenfolge der Fälle ist die Reihenfolge in der Ausgabe.
public enum ResourceType: String, CaseIterable, Sendable, Hashable, Comparable {
    case document, topDocument = "top-document", childDocument = "child-document", image
    case styleSheet = "style-sheet", script, font, raw, svgDocument = "svg-document", media
    case popup, ping, fetch, websocket, cspReport = "csp-report", other

    public static func < (a: Self, b: Self) -> Bool { index(a) < index(b) }
    private static func index(_ t: Self) -> Int { allCases.firstIndex(of: t) ?? 0 }
}

public enum LoadType: String, CaseIterable, Sendable, Hashable, Comparable {
    case firstParty = "first-party", thirdParty = "third-party"
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public enum LoadContext: String, CaseIterable, Sendable, Hashable, Comparable {
    case topFrame = "top-frame", childFrame = "child-frame"
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Genau eine Bedingung. Zwei Bedingungen in einer Regel verwerfen bei Safari die ganze Datei,
/// darum sind sie als Typ nicht baubar.
public enum Condition: Hashable, Sendable {
    case ifDomain([Domain])
    case unlessDomain([Domain])
    case ifTopURL([String])
    case unlessTopURL([String])
    case ifFrameURL([String])
    case unlessFrameURL([String])

    var key: String {
        switch self {
        case .ifDomain: "if-domain"
        case .unlessDomain: "unless-domain"
        case .ifTopURL: "if-top-url"
        case .unlessTopURL: "unless-top-url"
        case .ifFrameURL: "if-frame-url"
        case .unlessFrameURL: "unless-frame-url"
        }
    }

    var isEmpty: Bool {
        switch self {
        case let .ifDomain(d), let .unlessDomain(d): d.isEmpty
        case let .ifTopURL(u), let .unlessTopURL(u), let .ifFrameURL(u), let .unlessFrameURL(u): u.isEmpty
        }
    }

    var urlPatterns: [String] {
        switch self {
        case .ifDomain, .unlessDomain: []
        case let .ifTopURL(u), let .unlessTopURL(u), let .ifFrameURL(u), let .unlessFrameURL(u): u
        }
    }
}

/// Nur die dokumentierten Aktionen. `redirect`, `notify` und Ähnliches gibt es hier nicht.
public enum Action: Hashable, Sendable {
    case block
    case blockCookies
    case cssDisplayNone(selector: String)
    case ignorePreviousRules
    case makeHTTPS

    var typeName: String {
        switch self {
        case .block: "block"
        case .blockCookies: "block-cookies"
        case .cssDisplayNone: "css-display-none"
        case .ignorePreviousRules: "ignore-previous-rules"
        case .makeHTTPS: "make-https"
        }
    }
}

/// Eine geprüfte Regel. Jede Verletzung der Regeln für Safari wirft schon beim Anlegen.
public struct Rule: Hashable, Sendable {
    public let urlFilter: String
    public let urlFilterIsCaseSensitive: Bool
    public let resourceTypes: Set<ResourceType>
    public let loadTypes: Set<LoadType>
    public let loadContexts: Set<LoadContext>
    public let condition: Condition?
    /// Gilt für die Muster von `if-top-url` und `unless-top-url`. Muster nur für Schema und Host dürfen das immer setzen: WebKit schreibt beide klein. Es baut sie
    /// dann schneller.
    public let topURLFilterIsCaseSensitive: Bool
    public let action: Action

    public init(
        urlFilter: String,
        urlFilterIsCaseSensitive: Bool = false,
        resourceTypes: Set<ResourceType> = [],
        loadTypes: Set<LoadType> = [],
        loadContexts: Set<LoadContext> = [],
        condition: Condition? = nil,
        topURLFilterIsCaseSensitive: Bool = false,
        action: Action
    ) throws {
        let rule = Rule(unchecked: urlFilter, urlFilterIsCaseSensitive, resourceTypes, loadTypes, loadContexts, condition, action, topURLCaseSensitive: topURLFilterIsCaseSensitive)
        try rule.validate()
        self = rule
    }

    init(
        unchecked urlFilter: String, _ caseSensitive: Bool, _ resourceTypes: Set<ResourceType>,
        _ loadTypes: Set<LoadType>, _ loadContexts: Set<LoadContext>, _ condition: Condition?, _ action: Action, topURLCaseSensitive: Bool = false
    ) {
        self.urlFilter = urlFilter
        self.urlFilterIsCaseSensitive = caseSensitive
        self.resourceTypes = resourceTypes
        self.loadTypes = loadTypes
        self.loadContexts = loadContexts
        self.condition = condition
        self.topURLFilterIsCaseSensitive = topURLCaseSensitive
        self.action = action
    }

    /// Kurzbeschreibung für Fehlermeldungen.
    public var summary: String {
        var text = "\(action.typeName) url-filter=\"\(urlFilter)\""
        if case let .cssDisplayNone(selector) = action { text += " selector=\"\(selector)\"" }
        if let condition { text += " \(condition.key)" }
        return text
    }

    /// Der `url-filter` trifft jede Adresse.
    public var matchesEverything: Bool { Rule.matchAllFilters.contains(urlFilter) }

    /// Zählt für die zweite harte Grenze (65'534): alles treffender `url-filter` und eine Bedingung.
    public var isMatchAllConditional: Bool { matchesEverything && condition != nil }

    static let matchAllFilters: Set<String> = [".*", "^.*", ".*$", "^.*$", ".+", "^.+", ".+$", "^.+$"]

    private func validate() throws {
        func fail(_ problem: RuleProblem) -> RuleError { .invalidRule(rule: summary, problem: problem) }
        if urlFilter.isEmpty { throw fail(.emptyURLFilter) }
        if let why = RegexCheck.problem(in: urlFilter) { throw fail(.forbiddenURLFilter(why)) }
        if let condition {
            if condition.isEmpty { throw fail(.emptyConditionList) }
            for pattern in condition.urlPatterns {
                if pattern.isEmpty { throw fail(.emptyURLFilter) }
                if let why = RegexCheck.problem(in: pattern) { throw fail(.forbiddenURLFilter(why)) }
            }
        }
        if case let .cssDisplayNone(selector) = action {
            if selector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { throw fail(.emptySelector) }
            if let why = SelectorCheck.problem(in: selector) { throw fail(.invalidSelector(why)) }
        }
        if case .ignorePreviousRules = action, matchesEverything, !resourceTypes.isEmpty,
           resourceTypes.isSubset(of: [.document, .topDocument, .childDocument]) {
            throw fail(.hideExceptionLimitedToDocument)
        }
    }
}

import Foundation

/// Prüft die Einschränkungen für reguläre Ausdrücke.
enum RegexCheck {
    static func problem(in pattern: String) -> String? {
        let bytes = Array(pattern.utf8)
        var squareOpen = false
        var parenDepth = 0
        var i = 0
        while i < bytes.count {
            let c = bytes[i]
            if c >= 128 { return "Zeichen ausserhalb von ASCII" }
            if c < 32 || c == 127 { return "Steuerzeichen" }
            switch c {
            case UInt8(ascii: "\\"):
                guard i + 1 < bytes.count else { return "Backslash am Ende" }
                let n = bytes[i + 1]
                if n >= 128 { return "Zeichen ausserhalb von ASCII" }
                let isAlnum = (n >= 48 && n <= 57) || (n >= 65 && n <= 90) || (n >= 97 && n <= 122)
                if isAlnum { return "\\\(Character(UnicodeScalar(n))) ist nicht erlaubt (nur maskierte Satzzeichen wie \\.)" }
                i += 1
            case UInt8(ascii: "|"): return "| (Oder) ist nicht erlaubt"
            case UInt8(ascii: "{"), UInt8(ascii: "}"): return "{n} ist nicht erlaubt"
            case UInt8(ascii: "^"):
                if i != 0 && !squareOpen { return "^ nur am Anfang erlaubt" }
            case UInt8(ascii: "$"):
                if i != bytes.count - 1 && !squareOpen { return "$ nur am Ende erlaubt" }
            case UInt8(ascii: "["): squareOpen = true
            case UInt8(ascii: "]"): squareOpen = false
            case UInt8(ascii: "("):
                if !squareOpen {
                    if i + 1 < bytes.count, bytes[i + 1] == UInt8(ascii: "?") { return "(? (Lookahead, Gruppe ohne Zählung) ist nicht erlaubt" }
                    parenDepth += 1
                }
            case UInt8(ascii: ")"):
                if !squareOpen { parenDepth -= 1; if parenDepth < 0 { return "unbalancierte Klammer" } }
            default: break
            }
            i += 1
        }
        if squareOpen { return "[ ohne ]" }
        if parenDepth != 0 { return "unbalancierte Klammer" }
        return nil
    }
}

/// Strukturelle Prüfung eines Selektors. Sie fängt offene Klammern und eingeschleuste Regeln ab.
/// Die Prüfung mit der Wächterregel in einer `WKWebView` bleibt Aufgabe der Pipeline.
enum SelectorCheck {
    static func problem(in selector: String) -> String? {
        var stack: [Character] = []
        var quote: Character?
        var escaped = false
        var segmentHasContent = false
        let chars = Array(selector)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            defer { i += 1 }
            if escaped { escaped = false; segmentHasContent = true; continue }
            if c == "\\" { escaped = true; continue }
            if let q = quote {
                if c == q { quote = nil } else if c == "\n" || c == "\r" { return "Zeilenumbruch in Anführungszeichen" }
                continue
            }
            switch c {
            case "\"", "'": quote = c; segmentHasContent = true
            case "{", "}", ";": return "\(c) ist nicht erlaubt"
            case "/":
                if i + 1 < chars.count, chars[i + 1] == "*" { return "Kommentar ist nicht erlaubt" }
                segmentHasContent = true
            case "@": if !segmentHasContent { return "At-Regel ist nicht erlaubt" }
            case "(", "[": stack.append(c == "(" ? ")" : "]"); segmentHasContent = true
            case ")", "]":
                if stack.popLast() != c { return "unbalancierte Klammer" }
            case ",":
                if stack.isEmpty {
                    if !segmentHasContent { return "leerer Teil in der Selektorliste" }
                    segmentHasContent = false
                }
            default:
                if !c.isWhitespace { segmentHasContent = true }
            }
        }
        if quote != nil { return "Anführungszeichen nicht geschlossen" }
        if !stack.isEmpty { return "Klammer nicht geschlossen" }
        if escaped { return "Backslash am Ende" }
        if !segmentHasContent { return "leerer Teil in der Selektorliste" }
        return nil
    }
}
