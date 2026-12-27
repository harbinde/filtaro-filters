/// Bequeme, geprüfte Bausteine für die häufigen Regeln.
extension Rule {
    /// Allgemeine Ausblendregel ohne Bedingung.
    public static func hide(selector: String) throws -> Rule {
        try Rule(urlFilter: ".*", action: .cssDisplayNone(selector: selector))
    }

    /// Ausblendregel für einzelne Websites. Eine Regel für alle Domains.
    public static func hide(selector: String, on domains: [Domain]) throws -> Rule {
        try Rule(urlFilter: ".*", condition: .ifDomain(domains), action: .cssDisplayNone(selector: selector))
    }

    /// Ausnahme für Ausblendregeln auf den Domains. Nie auf `document` begrenzt.
    public static func hideException(on domains: [Domain]) throws -> Rule {
        try Rule(urlFilter: ".*", condition: .ifDomain(domains), action: .ignorePreviousRules)
    }

    /// Blockiert Drittanbieter-Anfragen an `host` und seine Subdomains, mit jedem Schema (`http`, `https`, `ws`, `wss`).
    public static func blockThirdParty(host: String, resourceTypes: Set<ResourceType> = []) throws -> Rule {
        let escaped = host.replacingOccurrences(of: ".", with: "\\.")
        return try Rule(
            urlFilter: "^[^:]+://([^/:]+\\.)?\(escaped)[/:]",
            resourceTypes: resourceTypes, loadTypes: [.thirdParty], action: .block
        )
    }
}

/// Die Regelgruppen einer Extension in der Reihenfolge der Ausgabe. Der Builder setzt sie
/// immer so zusammen, unabhängig davon, wie sie hier befüllt wurden.
public struct RuleGroups: Sendable, Equatable {
    /// 1. allgemeine Ausblendregeln ohne Bedingung
    public var genericHide: [Rule] = []
    /// 1b. allgemeine Ausblendregeln mit `unless-...`-Bedingung (EasyList: `~a.com##sel`), direkt hinter 1 und
    /// vor den `generichide`-Ausnahmen, damit diese sie mit aufheben
    public var genericHideConditional: [Rule] = []
    /// 2. Ausnahmen für allgemeine Ausblendregeln (`generichide`)
    public var genericHideExceptions: [Rule] = []
    /// 3. Ausblendregeln je Website
    public var siteHide: [Rule] = []
    /// 4. Ausnahmen für alle Ausblendregeln (`elemhide`)
    public var allHideExceptions: [Rule] = []
    /// 5. `block`, `block-cookies`, `make-https`
    public var network: [Rule] = []
    /// 5b. Abschlussregel für Hauptdokumente: steht fest hinter den gewöhnlichen Sperren (5) und hebt für das Laden
    /// einer Hauptseite oder eines Pop-ups alles Vorherige auf, damit eine Sperre ohne Typ die Website selbst nicht
    /// sperrt (ABP: ohne Typ trifft weder Dokument noch Pop-up). Der Builder schreibt sie nur, wenn der Wert `true` ist.
    public var documentClosingRule = false
    /// 5c. Sperren für `$document` und `$popup`, hinter der Abschlussregel. Jede nennt mindestens einen der Typen
    /// `top-document`, `document`, `popup`, dazu darf sie weitere nennen (verbundene Regel für `||host^` und `||host^$popup`)
    public var documentBlocks: [Rule] = []
    /// 6. Netzwerk-Ausnahmen
    public var networkExceptions: [Rule] = []
    /// 6b. Sperren mit `$important`: gelten trotz der Ausnahmen der Listen (6), aber nicht gegen eigene Ausnahmen (7).
    /// Immer mit Typen, weil sie hinter der Abschlussregel stehen
    public var importantBlocks: [Rule] = []
    /// 7a. eigene Ausnahmen
    public var customExceptions: [Rule] = []
    /// 7b. «Blockierung pausieren» für einzelne Websites, steht ganz am Ende
    public var pausedSites: [Domain] = []
    /// 7c. «Blockierung pausieren» für alles, steht ganz am Ende
    public var pauseAll = false

    public init() {}

    public init(
        genericHide: [Rule] = [], genericHideConditional: [Rule] = [], genericHideExceptions: [Rule] = [], siteHide: [Rule] = [],
        allHideExceptions: [Rule] = [], network: [Rule] = [], documentClosingRule: Bool = false,
        documentBlocks: [Rule] = [], networkExceptions: [Rule] = [], importantBlocks: [Rule] = [],
        customExceptions: [Rule] = [], pausedSites: [Domain] = [], pauseAll: Bool = false
    ) {
        self.genericHide = genericHide
        self.genericHideConditional = genericHideConditional
        self.documentClosingRule = documentClosingRule
        self.documentBlocks = documentBlocks
        self.genericHideExceptions = genericHideExceptions
        self.siteHide = siteHide
        self.allHideExceptions = allHideExceptions
        self.network = network
        self.networkExceptions = networkExceptions
        self.importantBlocks = importantBlocks
        self.customExceptions = customExceptions
        self.pausedSites = pausedSites
        self.pauseAll = pauseAll
    }

    /// Keine einzige Regel ausser der Pause. Die Abschlussregel allein zählt nicht (sie hat ohne Sperren nichts zu schliessen).
    var hasNoRules: Bool {
        genericHide.isEmpty && genericHideConditional.isEmpty && documentBlocks.isEmpty && genericHideExceptions.isEmpty && siteHide.isEmpty && allHideExceptions.isEmpty
            && network.isEmpty && networkExceptions.isEmpty && importantBlocks.isEmpty && customExceptions.isEmpty
    }
}
