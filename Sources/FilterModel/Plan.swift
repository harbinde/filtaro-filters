import SafariRules

/// Kennung eines Teils: `quelle@extension`, etwa `easylist@ads`. Ein Teil gehört genau einer Quelle und einer Extension.
public struct PartID: RawRepresentable, Hashable, Sendable, Comparable, Codable, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(source: SourceID, extension blocker: ContentBlockerExtension) {
        rawValue = "\(source.rawValue)@\(blocker.id)"
    }

    public var description: String { rawValue }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Wie die Datei einer Quelle aufgebaut ist.
public enum SourceFormat: String, Hashable, Sendable, Codable {
    /// Filtersyntax von Adblock Plus (EasyList und Verwandte).
    case abp
    /// Hosts-Datei (`0.0.0.0 host`). Der Zerleger macht daraus `||host^`-Filter ohne Optionen.
    case hosts
    /// Eine Domain je Zeile.
    case domainList
}

/// Auftrag an den Umwandler für eine Quelle. Er sagt, wohin die Regeln gehören und welche Grenzen gelten.
public struct ExtensionPlan: Sendable {
    public let source: SourceID
    public let format: SourceFormat
    /// Hier landen die Regeln der Quelle.
    public let home: ContentBlockerExtension
    /// Extensions mit Netzwerkregeln, die zusätzlich Ausnahmen der Quelle bekommen können (Ausnahmen gelten nur
    /// innerhalb derselben Extension, darum gehören sie in jede betroffene). Ohne `home`. Der Umwandler prüft für jede, ob eine Ausnahme dort
    /// etwas aufheben kann, und erzeugt nur dann einen Teil `quelle→extension`.
    public let exceptionTargets: [ContentBlockerExtension]
    /// Extensions mit Ausblendregeln, die `$generichide` und `$elemhide` der Quelle bekommen sollen. Ohne `home`.
    public let hideExceptionTargets: [ContentBlockerExtension]
    /// Obergrenzen beim Bündeln.
    public let limits: BundleLimits
    /// Prüft Selektoren in der WKWebView. `nil`: nur die strukturelle Prüfung des Regelmodells (`SelectorCheck`). Das Ergebnis
    /// der Prüfung bestimmt, welche Zeilen `Fate.invalidSelector` bekommen, darum läuft sie vor dem Bündeln.
    public let selectorVerifier: (any SelectorVerifying)?

    public init(
        source: SourceID, format: SourceFormat = .abp, home: ContentBlockerExtension,
        exceptionTargets: [ContentBlockerExtension] = [], hideExceptionTargets: [ContentBlockerExtension] = [],
        limits: BundleLimits = .standard, selectorVerifier: (any SelectorVerifying)? = nil
    ) {
        self.source = source
        self.format = format
        self.home = home
        self.exceptionTargets = exceptionTargets
        self.hideExceptionTargets = hideExceptionTargets
        self.limits = limits
        self.selectorVerifier = selectorVerifier
    }
}

/// Aufteilung der Regeln auf die Extensions. `ExtensionPlan` nennt nur die Heimat einer Quelle; was
/// darüber hinausgeht, steht hier.
public struct ConverterSettings: Sendable, Hashable {
    /// Extensions ohne jede Ausblendregel. Ihre Sperren ohne Typ bleiben ohne Typenliste, und `needsDocumentClosingRule`
    /// verlangt die Abschlussregel. In allen anderen Extensions werden die Typen ausgeschrieben.
    public var networkOnly: Set<ContentBlockerExtension>
    /// Wohin die Ausblendregeln kommen, wenn sie nicht in der Heimat der Quelle bleiben.
    public var hideHome: [ContentBlockerExtension: ContentBlockerExtension]
    /// Auf wie viele Content Blocker sich die Sperren einer Extension verteilen. Teil 1 ist die Extension selbst, Teil 2
    /// heisst `quelle@ads-2`. Die Zuteilung hängt nur an der Domain, damit eine neue Zeile keine andere verschiebt.
    public var networkParts: [ContentBlockerExtension: Int]
    /// Hosts, über die gewöhnliche Links laufen (Partnerprogramme, Klickmessung, Newsletter). Eine `$popup`-Zeile sperrt bei ihnen nur
    /// `window.open`, nie zusätzlich die Seite. Gilt auch für alles darüber und darunter: `track.a.example` nimmt `a.example` mit.
    public var openLinkHosts: Set<String>

    public init(
        networkOnly: Set<ContentBlockerExtension> = [], hideHome: [ContentBlockerExtension: ContentBlockerExtension] = [:],
        networkParts: [ContentBlockerExtension: Int] = [:], openLinkHosts: Set<String> = []
    ) {
        self.networkOnly = networkOnly
        self.hideHome = hideHome
        self.networkParts = networkParts
        self.openLinkHosts = openLinkHosts
    }

    /// `CB-Ads` und `CB-Privacy` nur Netzwerk, ihre Ausblendregeln in `CB-Regional`.
    public static let standard = ConverterSettings(networkOnly: [.ads, .privacy], hideHome: [.ads: .regional, .privacy: .regional])
}

public struct BundleLimits: Sendable, Hashable {
    /// Selektoren je Regel `css-display-none` (Safari-Ausfall trifft so höchstens so viele).
    public var selectorsPerRule: Int
    /// Alternativen, in die ein regulärer Ausdruck mit `|` höchstens zerlegt wird.
    public var regexAlternatives: Int

    public init(selectorsPerRule: Int = 200, regexAlternatives: Int = 20) {
        self.selectorsPerRule = selectorsPerRule
        self.regexAlternatives = regexAlternatives
    }

    public static let standard = BundleLimits()
}

/// Die fertigen Regeln einer Quelle für eine Extension, in den Gruppen des Regelmodells. Noch keine Datei: Die App setzt aus den
/// Teilen aller aktiven Quellen zusammen, hängt eigene Ausnahmen und die Pause an und baut die Datei mit `RuleBuilder`.
public struct RulePart: Sendable, Equatable {
    public let id: PartID
    public let source: SourceID
    public let blocker: ContentBlockerExtension
    /// `true`, wenn die Regeln der Quelle für diese Extension nur Ausnahmen sind, die sie aus ihrer Heimat
    /// mitliefert (`quelle→extension`). Der Teil ist nur aktiv, wenn die Kategorie seiner Quelle eingeschaltet ist.
    public let isExceptionCopy: Bool
    /// Die Gruppen. `documentClosingRule` bleibt hier immer `false`: Die Abschlussregel setzt, wer zusammensetzt (siehe unten).
    public let groups: RuleGroups
    /// `true`, wenn der Teil Netzwerkregeln ohne Typ enthält. Dann muss, wer zusammensetzt, `documentClosingRule`
    /// einschalten, sonst sperrt die Regel auch die Website selbst.
    public let needsDocumentClosingRule: Bool

    public init(
        id: PartID, source: SourceID, blocker: ContentBlockerExtension, isExceptionCopy: Bool = false,
        groups: RuleGroups, needsDocumentClosingRule: Bool
    ) {
        self.id = id
        self.source = source
        self.blocker = blocker
        self.isExceptionCopy = isExceptionCopy
        self.groups = groups
        self.needsDocumentClosingRule = needsDocumentClosingRule
    }
}

public struct Conversion: Sendable {
    public let parts: [RulePart]
    /// Schicksal jeder Zeile, gezählt. Die Summe ist `lineCount`.
    public let fates: [Fate: Int]
    /// Zeilen je Grund, höchstens 20 je Grund (für den Bericht). `unsupported`-Zeilen kommen mit ihrem Grund aus dem
    /// Zerleger, `invalidSelector` mit dem Grund `.invalidSelector`.
    public let samples: [Reason: [SourceLine]]
    /// Anzahl aller Zeilen, die in `convert` hineingingen.
    public let lineCount: Int
    /// Zahl nicht unterstützter Zeilen je Grund (alle, nicht nur die Beispiele).
    public let reasonCounts: [Reason: Int]

    public init(parts: [RulePart], fates: [Fate: Int], samples: [Reason: [SourceLine]], lineCount: Int, reasonCounts: [Reason: Int]) {
        self.parts = parts
        self.fates = fates
        self.samples = samples
        self.lineCount = lineCount
        self.reasonCounts = reasonCounts
    }

    /// Die Bilanz geht auf: Jede Zeile hat genau ein Schicksal.
    public var isBalanced: Bool { fates.values.reduce(0, +) == lineCount }
}
