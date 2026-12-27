/// Grund, warum eine Domain abgelehnt wird.
public enum DomainProblem: Equatable, Sendable {
    case empty
    case invalidScheme
    case ipv6NotSupported
    case invalidPort
    case invalidCharacters
    case invalidLabel(String)
    case tooLong
    case needsDot
    case numericTopLevel
    case wildcardNotAllowed
    case invalidIPAddress
}

/// Grund, warum eine einzelne Regel abgelehnt wird.
public enum RuleProblem: Equatable, Sendable {
    case emptyURLFilter
    case forbiddenURLFilter(String)
    case emptyConditionList
    case emptySelector
    case invalidSelector(String)
    /// Ausnahme mit alles treffendem `url-filter`, nur auf `document` begrenzt: wirkt nicht auf Ausblendregeln.
    case hideExceptionLimitedToDocument
}

/// Alle Fehler des Regelbaus. Jeder nennt die betroffene Eingabe oder Regel.
public enum RuleError: Error, Equatable, Sendable, CustomStringConvertible {
    case invalidRule(rule: String, problem: RuleProblem)
    case invalidDomain(input: String, problem: DomainProblem)
    /// Eine Regel steht in einer Gruppe, in die sie nicht gehört (etwa ein `block` bei den Ausblendregeln).
    case wrongGroup(group: String, rule: String)
    /// Überschreitung des Budgets. Es wird nie gekürzt. `limit...` sind die Grenzen.
    case budgetExceeded(
        blocker: ContentBlockerExtension,
        rules: Int, matchAllConditionalRules: Int, bytes: Int,
        limitRules: Int, limitMatchAllConditionalRules: Int, limitBytes: Int?
    )

    public var description: String {
        switch self {
        case let .invalidRule(rule, problem): "Ungültige Regel [\(rule)]: \(problem)"
        case let .invalidDomain(input, problem): "Ungültige Domain \"\(input)\": \(problem)"
        case let .wrongGroup(group, rule): "Regel [\(rule)] gehört nicht in die Gruppe \(group)"
        case let .budgetExceeded(blocker, rules, matchAll, bytes, limitRules, limitMatchAll, limitBytes):
            "Budget von \(blocker.targetName) überschritten: \(rules) Regeln (Grenze \(limitRules)), "
                + "\(matchAll) Regeln mit alles treffendem url-filter und Bedingung (Grenze \(limitMatchAll)), "
                + "\(bytes) Bytes (Grenze \(limitBytes.map(String.init) ?? "offen"))"
        }
    }
}
