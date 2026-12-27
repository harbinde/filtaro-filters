/// Muster eines Netzwerkfilters, ohne die Optionen hinter dem `$`. Der Zerleger schneidet die Optionen ab und
/// übersetzt nichts: Wie das Muster in einen `url-filter` wird, entscheidet allein der Umwandler.
public enum Pattern: Hashable, Sendable {
    /// `||host…`. `host` ist klein geschrieben und enthält nur den Host (ohne Port, ohne Pfad). `path` ist der
    /// Rest des Musters hinter dem Host, unverändert und mit allen ABP-Sonderzeichen (`^`, `*`, `|`): leer bei
    /// `||host`, `^` bei `||host^`, `/ads/*` bei `||host/ads/*`, `^*/ad.js` bei `||host^*/ad.js`.
    case host(String, path: String)
    /// Alles andere, was kein regulärer Ausdruck ist: das Muster unverändert, mit `|` am Rand, `*` und `^`
    /// (zum Beispiel `/ads/banner.gif`, `|https://x.example/a|`).
    case plain(String)
    /// `/regex/`: der Ausdruck ohne die beiden Schrägstriche, unverändert.
    case regex(String)
}

/// Ressourcentypen der Filtersyntax, so wie die Optionen heissen. Aliasse (`xhr`, `frame`, `3p`, `doc`) löst der
/// Zerleger auf.
public enum FilterType: String, CaseIterable, Hashable, Sendable, Comparable {
    case script, image, stylesheet, subdocument, xmlhttprequest, font, media, ping, websocket, other
    case popup, document, object, webrtc, webbundle

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

public enum Party: String, Hashable, Sendable {
    case firstParty, thirdParty
}

/// Wirkung einer Ausnahme auf die Seite selbst (`@@||site^$elemhide`).
public enum PageScope: String, CaseIterable, Hashable, Sendable, Comparable {
    case document, elemhide, generichide, specifichide

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Ein Eintrag in `domain=` oder vor `##`. Gilt in der Filtersyntax immer für die Domain und ihre Subdomains.
public struct DomainEntry: Hashable, Sendable, Comparable {
    /// Klein geschrieben, ohne `~` und ohne `.*`. Nicht in Punycode gewandelt (das macht der Umwandler).
    public var name: String
    /// `google.*`: `name` ist dann `google`.
    public var wildcardTLD: Bool

    public init(_ name: String, wildcardTLD: Bool = false) {
        self.name = name
        self.wildcardTLD = wildcardTLD
    }

    public static func < (a: Self, b: Self) -> Bool { (a.name, a.wildcardTLD ? 1 : 0) < (b.name, b.wildcardTLD ? 1 : 0) }
}

/// Domainbedingung eines Filters. Beide Listen in der Reihenfolge der Zeile. `~a` steht in `exclude`.
public struct DomainScope: Hashable, Sendable {
    public var include: [DomainEntry]
    public var exclude: [DomainEntry]

    public init(include: [DomainEntry] = [], exclude: [DomainEntry] = []) {
        self.include = include
        self.exclude = exclude
    }

    public static let any = DomainScope()
    public var isEmpty: Bool { include.isEmpty && exclude.isEmpty }
}

public struct NetworkFilter: Hashable, Sendable {
    public var pattern: Pattern
    /// `@@` am Anfang.
    public var isException: Bool
    /// Positive Typen (`$script,image`). `nil` heisst: keine Typangabe (bei ABP trifft das weder Hauptdokument noch Pop-up).
    public var types: Set<FilterType>?
    /// Verneinte Typen (`$~script`). Leer, wenn es keine gibt. Den Rest rechnet der Umwandler aus. Gibt es nur
    /// verneinte Typen, ist `types` `nil`.
    public var excludedTypes: Set<FilterType>
    public var party: Party?
    public var domains: DomainScope
    /// Nur bei Ausnahmen: `$document`, `$elemhide`, `$generichide`, `$specifichide`. Mehrere zugleich sind möglich.
    /// Bei einer Sperre ist `$document` ein Typ und steht in `types`, nie hier.
    public var pageScope: Set<PageScope>
    public var matchCase: Bool
    public var important: Bool
    /// Die Zeile ist nur ein Löschbefehl für die gleichlautende Regel ohne `badfilter`.
    public var badfilter: Bool

    public init(
        pattern: Pattern, isException: Bool = false, types: Set<FilterType>? = nil, excludedTypes: Set<FilterType> = [],
        party: Party? = nil, domains: DomainScope = .any, pageScope: Set<PageScope> = [],
        matchCase: Bool = false, important: Bool = false, badfilter: Bool = false
    ) {
        self.pattern = pattern
        self.isException = isException
        self.types = types
        self.excludedTypes = excludedTypes
        self.party = party
        self.domains = domains
        self.pageScope = pageScope
        self.matchCase = matchCase
        self.important = important
        self.badfilter = badfilter
    }
}

public struct HideFilter: Hashable, Sendable {
    /// Reines CSS. Erweiterte Selektoren, die sich in CSS umschreiben lassen (`:-abp-has()` zu `:has()`), schreibt der
    /// Zerleger um; alle anderen sind `.unsupported`. Sonst unverändert.
    public var selector: String
    /// `#@#`
    public var isException: Bool
    public var domains: DomainScope

    public init(selector: String, isException: Bool = false, domains: DomainScope = .any) {
        self.selector = selector
        self.isException = isException
        self.domains = domains
    }
}
