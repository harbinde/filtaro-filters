/// Gemeinsame Beispiele je Regelart, selbst geschrieben (keine Zeile aus einer Liste kopiert), mit dem erwarteten
/// Ergebnis als Daten. Zerleger und Umwandler arbeiten gegen dieselben Daten:
///
/// - `Beispiele.zerlegen`: eine Zeile, erwartet genau ein `ParsedLine`. Der Zerleger muss jede Zeile so zerlegen.
/// - `Beispiele.umwandeln`: Zeilen aus `zerlegen` (nach Namen), erwartet die Regeln, den Wert `needsDocumentClosingRule`
///   und die Schicksale. Der Umwandler beginnt mit `geparst` (ohne den Zerleger abzuwarten); wer beide verbindet, prüft
///   zusätzlich, dass Zerleger und Umwandler zusammen dasselbe ergeben.
///
/// Wer ein Beispiel für falsch hält, ändert es nicht selbst, sondern meldet es.
public enum Beispiele {
    public static let quelle: SourceID = "beispiel"

    /// Der Fall ohne Zeilenangabe, damit sich eine Zeile an jeder Stelle einer Liste einsetzen lässt.
    public enum Fall: Hashable, Sendable {
        case ignored
        case network(NetworkFilter)
        case hide(HideFilter)
        case unsupported(Reason)

        public func zerlegt(_ line: SourceLine) -> ParsedLine {
            switch self {
            case .ignored: .ignored(line)
            case let .network(f): .network(f, line)
            case let .hide(f): .hide(f, line)
            case let .unsupported(r): .unsupported(r, line)
            }
        }
    }

    public struct Zerlegen: Hashable, Sendable {
        public let name: String
        /// Sperre, Ausnahme, Ausblenden, Optionen, nicht unterstützt, ignoriert
        public let art: String
        public let text: String
        public let erwartet: Fall

        /// Die Zeile als `SourceLine` (Nummer 1) und das erwartete Ergebnis dazu.
        public var zeile: SourceLine { SourceLine(source: Beispiele.quelle, number: 1, text: text) }
        public var erwartetZerlegt: ParsedLine { erwartet.zerlegt(zeile) }
    }

    public struct Umwandeln: Hashable, Sendable {
        public let name: String
        /// Namen aus `zerlegen`, in dieser Reihenfolge, auch doppelt. Zeilennummern zählen ab 1.
        public let namen: [String]
        /// Erwartete Regeln der Heimat-Extension je Gruppe (Namen wie in `RuleGroups`: genericHide, genericHideConditional,
        /// genericHideExceptions, siteHide, allHideExceptions, network, documentBlocks, networkExceptions). Jede Regel
        /// als kompaktes JSON genau so, wie `RuleBuilder` sie schreibt. Die Reihenfolge innerhalb einer Gruppe zählt nicht.
        /// Eine Gruppe, die fehlt, bleibt leer. Gibt es keine Regel, gibt es keinen Teil.
        public let gruppen: [String: [String]]
        public let braucheAbschlussregel: Bool
        public let schicksale: [Fate: Int]

        public var zeilen: [SourceLine] {
            namen.enumerated().map { SourceLine(source: Beispiele.quelle, number: $0.offset + 1, text: Beispiele.text($0.element)) }
        }

        /// Dasselbe als Ergebnis des Zerlegers, damit der Umwandler ohne Zerleger arbeiten kann.
        public var geparst: [ParsedLine] {
            namen.enumerated().map { i, name in
                Beispiele.zerlegen.first { $0.name == name }!.erwartet
                    .zerlegt(SourceLine(source: Beispiele.quelle, number: i + 1, text: Beispiele.text(name)))
            }
        }
    }

    static func text(_ name: String) -> String { zerlegen.first { $0.name == name }!.text }

    // MARK: Hilfen zum Schreiben

    private static func z(_ name: String, _ art: String, _ text: String, _ fall: Fall) -> Zerlegen {
        Zerlegen(name: name, art: art, text: text, erwartet: fall)
    }
    private static func netz(_ pattern: Pattern, ausnahme: Bool = false, typen: Set<FilterType>? = nil, ohne: Set<FilterType> = [],
                             partei: Party? = nil, domains: DomainScope = .any, seite: Set<PageScope> = [],
                             gross: Bool = false, wichtig: Bool = false, bad: Bool = false) -> Fall {
        .network(NetworkFilter(pattern: pattern, isException: ausnahme, types: typen, excludedTypes: ohne, party: partei,
                               domains: domains, pageScope: seite, matchCase: gross, important: wichtig, badfilter: bad))
    }
    private static func blende(_ selector: String, ausnahme: Bool = false, _ domains: DomainScope = .any) -> Fall {
        .hide(HideFilter(selector: selector, isException: ausnahme, domains: domains))
    }
    private static func d(_ namen: String...) -> DomainScope { DomainScope(include: namen.map { DomainEntry($0) }) }

    // MARK: Zerlegen

    public static let zerlegen: [Zerlegen] = [
        // ignoriert
        z("leer", "ignoriert", "", .ignored),
        z("kommentar", "ignoriert", "! Beispielkommentar", .ignored),
        z("kopf", "ignoriert", "[Adblock Plus 2.0]", .ignored),
        z("kopf-titel", "ignoriert", "! Title: Beispielliste", .ignored),

        // Sperren
        z("host-einfach", "Sperre", "||ads.example.com^", netz(.host("ads.example.com", path: "^"))),
        z("host-ohne-caret", "Sperre", "||ads.example.com", netz(.host("ads.example.com", path: ""))),
        z("host-grossbuchstaben", "Sperre", "||Ads.Example.COM^", netz(.host("ads.example.com", path: "^"))),
        z("host-eltern", "Sperre", "||example.com^", netz(.host("example.com", path: "^"))),
        z("host-pfad", "Sperre", "||cdn.example.org/ads/*", netz(.host("cdn.example.org", path: "/ads/*"))),
        z("plain-pfad", "Sperre", "/ads/banner.gif", netz(.plain("/ads/banner.gif"))),
        z("plain-bild", "Sperre", "/ads/banner.gif$image", netz(.plain("/ads/banner.gif"), typen: [.image])),
        z("plain-caret", "Sperre", "/ad^*banner$image", netz(.plain("/ad^*banner"), typen: [.image])),
        z("plain-anker", "Sperre", "|https://x.example/a|", netz(.plain("|https://x.example/a|"))),
        z("regex", "Sperre", #"/ads[0-9]+\.example\.com/$script"#, netz(.regex(#"ads[0-9]+\.example\.com"#), typen: [.script])),

        // Optionen
        z("host-third-party", "Optionen", "||ads.example.com^$third-party", netz(.host("ads.example.com", path: "^"), partei: .thirdParty)),
        z("host-3p", "Optionen", "||ads.example.com^$3p", netz(.host("ads.example.com", path: "^"), partei: .thirdParty)),
        z("host-erstpartei", "Optionen", "||ads.example.com^$~third-party", netz(.host("ads.example.com", path: "^"), partei: .firstParty)),
        z("host-1p", "Optionen", "||ads.example.com^$1p", netz(.host("ads.example.com", path: "^"), partei: .firstParty)),
        z("host-typen", "Optionen", "||tracker.example.net^$script,image", netz(.host("tracker.example.net", path: "^"), typen: [.script, .image])),
        z("host-typ-aliasse", "Optionen", "||ads.example.com^$xhr,frame", netz(.host("ads.example.com", path: "^"), typen: [.xmlhttprequest, .subdocument])),
        z("host-typ-verneint", "Optionen", "||ads.example.com^$~script", netz(.host("ads.example.com", path: "^"), ohne: [.script])),
        z("host-typ-und-partei", "Optionen", "||ads.example.com^$image,~third-party",
          netz(.host("ads.example.com", path: "^"), typen: [.image], partei: .firstParty)),
        z("host-ping", "Optionen", "||ads.example.com^$ping", netz(.host("ads.example.com", path: "^"), typen: [.ping])),
        z("host-ping-websocket", "Optionen", "||ads.example.com^$ping,websocket", netz(.host("ads.example.com", path: "^"), typen: [.ping, .websocket])),
        z("host-erstpartei-stylesheet", "Optionen", "||cdn.example.org/ads/*$stylesheet,~third-party",
          netz(.host("cdn.example.org", path: "/ads/*"), typen: [.stylesheet], partei: .firstParty)),
        z("host-domain", "Optionen", "||ads.example.com^$domain=news.example.org|blog.example.org",
          netz(.host("ads.example.com", path: "^"), domains: d("news.example.org", "blog.example.org"))),
        z("host-domain-ausgenommen", "Optionen", "||ads.example.com^$domain=~good.example.org",
          netz(.host("ads.example.com", path: "^"), domains: DomainScope(exclude: [DomainEntry("good.example.org")]))),
        z("host-domain-gemischt", "Optionen", "||ads.example.com^$domain=example.org|~sub.example.org",
          netz(.host("ads.example.com", path: "^"),
               domains: DomainScope(include: [DomainEntry("example.org")], exclude: [DomainEntry("sub.example.org")]))),
        z("host-domain-wildcard", "Optionen", "||ads.example.com^$domain=google.*",
          netz(.host("ads.example.com", path: "^"), domains: DomainScope(include: [DomainEntry("google", wildcardTLD: true)]))),
        z("host-match-case", "Optionen", "||ads.example.com/Ban$match-case", netz(.host("ads.example.com", path: "/Ban"), gross: true)),
        z("host-important", "Optionen", "||ads.example.com^$important", netz(.host("ads.example.com", path: "^"), wichtig: true)),
        z("host-badfilter", "Optionen", "||ads.example.com^$badfilter", netz(.host("ads.example.com", path: "^"), bad: true)),
        z("host-dokument", "Optionen", "||ads.example.com^$document", netz(.host("ads.example.com", path: "^"), typen: [.document])),
        z("host-popup", "Optionen", "||pop.example.com^$popup", netz(.host("pop.example.com", path: "^"), typen: [.popup])),

        // Ausnahmen
        z("ausnahme-skript", "Ausnahme", "@@||ads.example.com/player.js$script",
          netz(.host("ads.example.com", path: "/player.js"), ausnahme: true, typen: [.script])),
        z("ausnahme-generichide", "Ausnahme", "@@||example.com^$generichide", netz(.host("example.com", path: "^"), ausnahme: true, seite: [.generichide])),
        z("ausnahme-elemhide", "Ausnahme", "@@||example.com^$elemhide", netz(.host("example.com", path: "^"), ausnahme: true, seite: [.elemhide])),
        z("ausnahme-elemhide-pfad", "Ausnahme", "@@||example.com/shop/$elemhide",
          netz(.host("example.com", path: "/shop/"), ausnahme: true, seite: [.elemhide])),
        z("ausnahme-specifichide", "Ausnahme", "@@||example.com^$specifichide", netz(.host("example.com", path: "^"), ausnahme: true, seite: [.specifichide])),
        z("ausnahme-dokument", "Ausnahme", "@@||example.com^$document", netz(.host("example.com", path: "^"), ausnahme: true, seite: [.document])),
        z("ausnahme-generichide-elemhide", "Ausnahme", "@@||example.com^$generichide,elemhide",
          netz(.host("example.com", path: "^"), ausnahme: true, seite: [.generichide, .elemhide])),

        // Ausblenden
        z("hide-allgemein", "Ausblenden", "##.ad-box", blende(".ad-box")),
        z("hide-allgemein-2", "Ausblenden", "##.ad-wide", blende(".ad-wide")),
        z("hide-banner", "Ausblenden", "##.banner", blende(".banner")),
        z("hide-keep", "Ausblenden", "##.keep", blende(".keep")),
        z("hide-has", "Ausblenden", "##div:has(> .sponsor)", blende("div:has(> .sponsor)")),
        z("hide-liste", "Ausblenden", "##.a, .b", blende(".a, .b")),
        z("hide-domain", "Ausblenden", "example.com##.banner", blende(".banner", d("example.com"))),
        z("hide-domain-gross", "Ausblenden", "Example.com##.Banner", blende(".Banner", d("example.com"))),
        z("hide-a-x", "Ausblenden", "a.com##.x", blende(".x", d("a.com"))),
        z("hide-b-x", "Ausblenden", "b.org##.x", blende(".x", d("b.org"))),
        z("hide-ab-x", "Ausblenden", "a.com,b.org##.x", blende(".x", d("a.com", "b.org"))),
        z("hide-ab-y", "Ausblenden", "a.com,b.org##.y", blende(".y", d("a.com", "b.org"))),
        z("hide-unless", "Ausblenden", "~example.com##.promo", blende(".promo", DomainScope(exclude: [DomainEntry("example.com")]))),
        z("hide-domain-und-unter", "Ausblenden", "example.com,~sub.example.com##.x",
          blende(".x", DomainScope(include: [DomainEntry("example.com")], exclude: [DomainEntry("sub.example.com")]))),
        z("hide-wildcard", "Ausblenden", "google.*##.x", blende(".x", DomainScope(include: [DomainEntry("google", wildcardTLD: true)]))),
        z("hide-ausnahme-domain", "Ausblenden", "example.com#@#.banner", blende(".banner", ausnahme: true, d("example.com"))),
        z("hide-ausnahme-ueberall", "Ausblenden", "#@#.banner", blende(".banner", ausnahme: true)),
        z("hide-abp-has", "Ausblenden", "example.com#?#div:-abp-has(.ad)", blende("div:has(.ad)", d("example.com"))),

        // nicht unterstützt
        z("csp", "nicht unterstützt", "||x.example^$csp=script-src 'none'", .unsupported(.unsupportedOption("csp"))),
        z("rewrite", "nicht unterstützt", "||x.example^$rewrite=abp-resource:blank-js", .unsupported(.unsupportedOption("rewrite"))),
        z("redirect", "nicht unterstützt", "||x.example^$redirect=noopjs", .unsupported(.unsupportedOption("redirect"))),
        z("removeparam", "nicht unterstützt", "||x.example^$removeparam=utm_source", .unsupported(.unsupportedOption("removeparam"))),
        z("nur-object", "nicht unterstützt", "||x.example^$object", .unsupported(.unsupportedTypeOnly(.object))),
        z("unbekannte-option", "nicht unterstützt", "||x.example^$frobnicate", .unsupported(.unknownOption("frobnicate"))),
        z("skriptlet", "nicht unterstützt", "example.com##+js(abort-on-property-read, foo)", .unsupported(.scriptlet)),
        z("skript-einschleusen", "nicht unterstützt", "example.com#$#abort-on-property-read foo", .unsupported(.scriptlet)),
        z("html-filter", "nicht unterstützt", "example.com##^script:has-text(ad)", .unsupported(.htmlFilter)),
        z("has-text", "nicht unterstützt", "example.com##.a:has-text(Anzeige)", .unsupported(.extendedSelector("has-text"))),
        z("abp-contains", "nicht unterstützt", "example.com#?#.a:-abp-contains(Anzeige)", .unsupported(.extendedSelector("-abp-contains"))),
        z("xpath", "nicht unterstützt", "example.com##.a:xpath(//div)", .unsupported(.extendedSelector("xpath"))),
        z("style", "nicht unterstützt", "example.com##.a:style(color: red)", .unsupported(.styleOrRemove)),
        z("remove", "nicht unterstützt", "example.com##.a:remove()", .unsupported(.styleOrRemove)),
    ]

    // MARK: Umwandeln (Heimat-Extension `ads`, Quelle `beispiel`)

    private static let alle = #"^[^:]+://([^/:]+\\.)?ads\\.example\\.com[/:]"#
    private static func sperre(_ filter: String, _ extra: String = "") -> String {
        #"{"trigger":{"url-filter":"\#(filter)"\#(extra)},"action":{"type":"block"}}"#
    }
    private static func ausblenden(_ bedingung: String, _ selector: String) -> String {
        #"{"trigger":{"url-filter":".*"\#(bedingung)},"action":{"type":"css-display-none","selector":"\#(selector)"}}"#
    }
    private static func ausnahme(_ filter: String, _ extra: String = "") -> String {
        #"{"trigger":{"url-filter":"\#(filter)"\#(extra)},"action":{"type":"ignore-previous-rules"}}"#
    }

    public static let umwandeln: [Umwandeln] = [
        Umwandeln(name: "sperre-host", namen: ["host-einfach"], gruppen: ["network": [sperre(alle)]],
                  braucheAbschlussregel: true, schicksale: [.converted: 1]),
        Umwandeln(name: "sperre-drittpartei", namen: ["host-third-party"],
                  gruppen: ["network": [sperre(alle, #","load-type":["third-party"]"#)]],
                  braucheAbschlussregel: true, schicksale: [.converted: 1]),
        Umwandeln(name: "sperre-typen", namen: ["host-typen"],
                  gruppen: ["network": [sperre(#"^[^:]+://([^/:]+\\.)?tracker\\.example\\.net[/:]"#, #","resource-type":["image","script"]"#)]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        Umwandeln(name: "sperre-erstpartei-stylesheet", namen: ["host-erstpartei-stylesheet"],
                  gruppen: ["network": [sperre(#"^[^:]+://([^/:]+\\.)?cdn\\.example\\.org/ads/"#,
                                               #","resource-type":["style-sheet"],"load-type":["first-party"]"#)]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        // `$ping` heisst in Safari `ping` und `other`
        Umwandeln(name: "sperre-ping", namen: ["host-ping"],
                  gruppen: ["network": [sperre(alle, #","resource-type":["ping","other"]"#)]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        Umwandeln(name: "sperre-ping-websocket", namen: ["host-ping-websocket"],
                  gruppen: ["network": [sperre(alle, #","resource-type":["ping","websocket","other"]"#)]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        Umwandeln(name: "sperre-domain-bedingung", namen: ["host-domain"],
                  gruppen: ["network": [sperre(alle, #","if-domain":["*blog.example.org","*news.example.org"]"#)]],
                  braucheAbschlussregel: true, schicksale: [.converted: 1]),
        Umwandeln(name: "sperre-domain-ausgenommen", namen: ["host-domain-ausgenommen"],
                  gruppen: ["network": [sperre(alle, #","unless-domain":["*good.example.org"]"#)]],
                  braucheAbschlussregel: true, schicksale: [.converted: 1]),
        Umwandeln(name: "sperre-match-case", namen: ["host-match-case"],
                  gruppen: ["network": [sperre(#"^[^:]+://([^/:]+\\.)?ads\\.example\\.com/Ban"#, #","url-filter-is-case-sensitive":true"#)]],
                  braucheAbschlussregel: true, schicksale: [.converted: 1]),
        Umwandeln(name: "sperre-plain-bild", namen: ["plain-bild"],
                  gruppen: ["network": [sperre(#"/ads/banner\\.gif"#, #","resource-type":["image"]"#)]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        Umwandeln(name: "sperre-caret-in-der-mitte", namen: ["plain-caret"],
                  gruppen: ["network": [sperre("/ad[^a-zA-Z0-9_.%-].*banner", #","resource-type":["image"]"#)]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        Umwandeln(name: "sperre-dokument-und-popup", namen: ["host-dokument", "host-popup"],
                  gruppen: ["documentBlocks": [
                    sperre(alle, #","resource-type":["top-document"]"#),
                    sperre(#"^[^:]+://([^/:]+\\.)?pop\\.example\\.com[/:]"#, #","resource-type":["popup"]"#),
                  ]],
                  braucheAbschlussregel: false, schicksale: [.converted: 2]),
        Umwandeln(name: "ausnahme-skript", namen: ["ausnahme-skript"],
                  gruppen: ["networkExceptions": [ausnahme(#"^[^:]+://([^/:]+\\.)?ads\\.example\\.com/player\\.js"#, #","resource-type":["script"]"#)]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        Umwandeln(name: "ausnahme-generichide", namen: ["ausnahme-generichide"],
                  gruppen: ["genericHideExceptions": [ausnahme(".*", #","if-domain":["*example.com"]"#)]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        Umwandeln(name: "ausnahme-elemhide", namen: ["ausnahme-elemhide"],
                  gruppen: ["allHideExceptions": [ausnahme(".*", #","if-domain":["*example.com"]"#)]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        Umwandeln(name: "ausblenden-allgemein-buendeln", namen: ["hide-allgemein", "hide-allgemein-2"],
                  gruppen: ["genericHide": [ausblenden("", ".ad-box,.ad-wide")]],
                  braucheAbschlussregel: false, schicksale: [.converted: 2]),
        Umwandeln(name: "ausblenden-eine-domain", namen: ["hide-domain"],
                  gruppen: ["siteHide": [ausblenden(#","if-domain":["*example.com"]"#, ".banner")]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        Umwandeln(name: "ausblenden-domains-vereinen", namen: ["hide-a-x", "hide-b-x"],
                  gruppen: ["siteHide": [ausblenden(#","if-domain":["*a.com","*b.org"]"#, ".x")]],
                  braucheAbschlussregel: false, schicksale: [.converted: 2]),
        Umwandeln(name: "ausblenden-selektoren-verbinden", namen: ["hide-ab-x", "hide-ab-y"],
                  gruppen: ["siteHide": [ausblenden(#","if-domain":["*a.com","*b.org"]"#, ".x,.y")]],
                  braucheAbschlussregel: false, schicksale: [.converted: 2]),
        Umwandeln(name: "ausblenden-unless-domain", namen: ["hide-unless"],
                  gruppen: ["genericHideConditional": [ausblenden(#","unless-domain":["*example.com"]"#, ".promo")]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1]),
        Umwandeln(name: "ausblenden-ausnahme-auf-domain", namen: ["hide-banner", "hide-ausnahme-domain"],
                  gruppen: ["genericHideConditional": [ausblenden(#","unless-domain":["*example.com"]"#, ".banner")]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1, .applied: 1]),
        Umwandeln(name: "ausblenden-ausnahme-ueberall", namen: ["hide-banner", "hide-keep", "hide-ausnahme-ueberall"],
                  gruppen: ["genericHide": [ausblenden("", ".keep")]],
                  braucheAbschlussregel: false, schicksale: [.converted: 1, .applied: 2]),
        Umwandeln(name: "badfilter-hebt-auf", namen: ["host-einfach", "host-badfilter"],
                  gruppen: [:], braucheAbschlussregel: false, schicksale: [.cancelledByBadfilter: 2]),
        Umwandeln(name: "doppelte-zeile", namen: ["host-einfach", "host-einfach"],
                  gruppen: ["network": [sperre(alle)]], braucheAbschlussregel: true, schicksale: [.converted: 1, .duplicate: 1]),
        Umwandeln(name: "host-ueberdeckt", namen: ["host-eltern", "host-einfach"],
                  gruppen: ["network": [sperre(#"^[^:]+://([^/:]+\\.)?example\\.com[/:]"#)]],
                  braucheAbschlussregel: true, schicksale: [.converted: 1, .covered: 1]),
        Umwandeln(name: "nicht-unterstuetzt-und-kommentar", namen: ["kommentar", "csp", "skriptlet"],
                  gruppen: [:], braucheAbschlussregel: false, schicksale: [.ignored: 1, .unsupported: 2]),
    ]
}
