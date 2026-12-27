import FilterModel
import SafariRules

/// Ein Muster in Safaris `url-filter`. Mehrere Filter heissen «einer davon trifft» und werden je eine Regel.
struct TranslatedPattern: Hashable, Sendable {
    var filters: [String]
    /// Fester Host in ASCII, wenn das Muster mit `||host` beginnt.
    var host: String?
    /// Das Muster ist genau `||host^`: Es sperrt den ganzen Host samt Unterhosts.
    var isWholeHost = false
    var matchesEverything: Bool { filters == [".*"] }
}

/// Übersetzt Muster, geschrieben nach der Filterdokumentation von Adblock Plus und den
/// Einschränkungen von Safari.
enum PatternTranslation {
    /// Anfang jedes Host-Musters: beliebiges Schema, beliebig viele Unterhosts.
    static let hostPrefix = #"^[^:]+://([^/:]+\.)?"#
    /// `^` in der Filtersyntax: ein Zeichen, das weder Buchstabe, Ziffer noch `_ . % -` ist.
    static let separator = "[^a-zA-Z0-9_.%-]"
    /// Hinter dem Host folgt in jeder Adresse ein Pfad oder ein Port.
    static let hostEnd = "[/:]"

    enum Outcome: Equatable {
        case ok(TranslatedPattern)
        case failed(Reason)
    }

    static func translate(_ pattern: Pattern, limits: BundleLimits) -> Outcome {
        let result: TranslatedPattern
        switch pattern {
        case let .regex(text):
            guard let filters = RegexTranslation.translate(text, maxAlternatives: limits.regexAlternatives) else { return .failed(.regexNotSupported) }
            result = TranslatedPattern(filters: filters)
        case let .host(name, path):
            guard let host = DomainForm.ascii(name) else { return .failed(.invalidPattern) }
            result = translateHost(host, path: Array(path.utf8))
        case let .plain(text):
            result = translatePlain(Array(text.utf8))
        }
        // Letzte Kontrolle durch die Prüfung des Regelmodells: Ein verbotener `url-filter` würde die ganze Datei verwerfen.
        for filter in result.filters where (try? Rule(urlFilter: filter, action: .block)) == nil {
            if case .regex = pattern { return .failed(.regexNotSupported) }
            return .failed(.invalidPattern)
        }
        return .ok(result)
    }

    private static func translateHost(_ host: String, path: [UInt8]) -> TranslatedPattern {
        let prefix = hostPrefix + escaped(Array(host.utf8)[...])
        if path == Array("^".utf8) || path == Array("^*".utf8) {
            return TranslatedPattern(filters: [prefix + hostEnd], host: host, isWholeHost: true)
        }
        if path.isEmpty { return TranslatedPattern(filters: [prefix], host: host) }
        // `||host|`: Eine Adresse endet nie direkt hinter dem Host, gemeint ist die Startseite.
        if path == Array("|".utf8) || path == Array("^|".utf8) { return TranslatedPattern(filters: [prefix + "/$"], host: host) }
        if path[0] == UInt8(ascii: "^") {
            return TranslatedPattern(filters: body(path[1...]).map { prefix + hostEnd + $0 }, host: host)
        }
        return TranslatedPattern(filters: body(path[...]).map { prefix + $0 }, host: host)
    }

    private static func translatePlain(_ text: [UInt8]) -> TranslatedPattern {
        var rest = text[...]
        let pipe = UInt8(ascii: "|"), star = UInt8(ascii: "*"), caret = UInt8(ascii: "^")
        var prefix = ""
        if rest.count >= 2, rest[0] == pipe, rest[1] == pipe {
            // `||` mit offenem Host (`a-*.b^`, `203.0.`, `*.b^`).
            rest = rest.dropFirst(2)
            prefix = hostPrefix
            if rest.first == star { prefix = "^[^:]+://.*"; rest = rest.drop { $0 == star } }
            // Endet das Muster mit dem Trenner hinter dem Host, genügt eine Regel: Hinter einem Host steht immer etwas.
            let withoutStar = trimEnd(rest, star)
            if withoutStar.last == caret, !withoutStar.dropLast().contains(where: { $0 == caret || $0 == UInt8(ascii: "/") }) {
                return TranslatedPattern(filters: [prefix + escaped(withoutStar)])
            }
        } else if rest.first == pipe {
            prefix = "^"
            rest = rest.dropFirst()
            if rest.first == star { prefix = ""; rest = rest.drop { $0 == star } }
        } else {
            rest = rest.drop { $0 == star }
        }
        let filters = body(rest).map { prefix + $0 }
        if filters.contains(where: { $0.isEmpty || $0 == "^" || $0 == "$" || $0 == "^$" }) { return TranslatedPattern(filters: [".*"]) }
        return TranslatedPattern(filters: filters)
    }

    /// Der Teil hinter Anker und Host. `^` am Ende darf auch das Ende der Adresse sein, das gibt eine zweite Regel.
    private static func body(_ text: ArraySlice<UInt8>) -> [String] {
        let pipe = UInt8(ascii: "|"), star = UInt8(ascii: "*"), caret = UInt8(ascii: "^")
        var rest = text
        var end = ""
        if rest.last == pipe {
            rest = rest.dropLast()
            // `foo*|` ist dasselbe wie `foo`.
            if rest.last != star { end = "$" }
        }
        if end.isEmpty { rest = trimEnd(rest, star) }
        var carets = 0
        while rest.last == caret { carets += 1; rest = rest.dropLast() }
        let base = escaped(rest)
        guard carets > 0 else { return [base + end] }
        var out: [String] = []
        for k in stride(from: carets, through: 0, by: -1) {
            out.append(base + String(repeating: separator, count: k) + (k < carets ? "$" : end))
        }
        return out
    }

    private static func trimEnd(_ s: ArraySlice<UInt8>, _ c: UInt8) -> ArraySlice<UInt8> {
        var s = s
        while s.last == c { s = s.dropLast() }
        return s
    }

    /// Maskiert für reguläre Ausdrücke, `*` und `^` übersetzt. Leerzeichen und alles ausserhalb von ASCII werden so
    /// prozentkodiert, wie sie in der Adresse stehen.
    static func escaped(_ s: ArraySlice<UInt8>) -> String {
        let hex = Array("0123456789ABCDEF".utf8)
        var out: [UInt8] = []
        out.reserveCapacity(s.count + 16)
        var previousStar = false
        for c in s {
            let isStar = c == UInt8(ascii: "*")
            defer { previousStar = isStar }
            switch c {
            case UInt8(ascii: "*"): if !previousStar { out.append(contentsOf: ".*".utf8) }
            case UInt8(ascii: "^"): out.append(contentsOf: separator.utf8)
            case UInt8(ascii: "."), UInt8(ascii: "+"), UInt8(ascii: "?"), UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "["),
                 UInt8(ascii: "]"), UInt8(ascii: "{"), UInt8(ascii: "}"), UInt8(ascii: "|"), UInt8(ascii: "\\"), UInt8(ascii: "$"):
                out.append(UInt8(ascii: "\\")); out.append(c)
            case 0...32, 127...255:
                out.append(UInt8(ascii: "%")); out.append(hex[Int(c >> 4)]); out.append(hex[Int(c & 15)])
            default: out.append(c)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
