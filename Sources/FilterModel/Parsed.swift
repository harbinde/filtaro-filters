/// Warum eine Zeile nicht umgewandelt wird. Jeder Fall hat einen stabilen `code` für Berichte und Zähler.
/// Eine unbekannte Option macht immer die ganze Zeile unterstützt-nicht, nie «Option ignorieren».
public enum Reason: Hashable, Sendable, CustomStringConvertible {
    /// Option, die der Zerleger nicht kennt (neue Syntax in einer Liste).
    case unknownOption(String)
    /// Bekannte Option, die Safari nicht kann (`csp`, `rewrite`, `redirect`, `removeparam`, `denyallow` …).
    case unsupportedOption(String)
    /// Der einzige Typ ist einer, den Safari nicht kennt (`object`, `webrtc`, `webbundle`).
    case unsupportedTypeOnly(FilterType)
    /// Skriptlet oder Skript-Einschleusung (`##+js()`, `#$#`, `#%#`).
    case scriptlet
    /// HTML-Filter `##^`.
    case htmlFilter
    /// Erweiterter Selektor, der sich nicht in CSS umschreiben lässt (`:has-text`, `:xpath`, `:upward` …); Name der Pseudoklasse.
    case extendedSelector(String)
    /// Stilvorgabe oder Entfernen statt Ausblenden (`:style()`, `:remove()`).
    case styleOrRemove
    /// Regulärer Ausdruck ausserhalb der Teilmenge, die Safari kann.
    case regexNotSupported
    /// Muster oder Domain lässt sich nicht in Safari-Form bringen (Nicht-ASCII ohne Punycode, ungültige Domain).
    case invalidPattern
    /// Der Selektor besteht die Prüfung nicht (strukturell oder in der WKWebView).
    case invalidSelector
    /// Zeile hat keine erkennbare Form oder ist leer nach dem Zerlegen.
    case malformed

    public var code: String {
        switch self {
        case let .unknownOption(name): "unknown-option:\(name)"
        case let .unsupportedOption(name): "unsupported-option:\(name)"
        case let .unsupportedTypeOnly(type): "unsupported-type:\(type.rawValue)"
        case .scriptlet: "scriptlet"
        case .htmlFilter: "html-filter"
        case let .extendedSelector(name): "extended-selector:\(name)"
        case .styleOrRemove: "style-or-remove"
        case .regexNotSupported: "regex-not-supported"
        case .invalidPattern: "invalid-pattern"
        case .invalidSelector: "invalid-selector"
        case .malformed: "malformed"
        }
    }

    public var description: String { code }
}

/// Ergebnis des Zerlegens: jede Zeile wird genau ein Fall.
public enum ParsedLine: Hashable, Sendable {
    /// Leerzeile, Kommentar (`!`), Kopf (`[Adblock Plus 2.0]`, `! Title:`).
    case ignored(SourceLine)
    case network(NetworkFilter, SourceLine)
    case hide(HideFilter, SourceLine)
    case unsupported(Reason, SourceLine)

    public var line: SourceLine {
        switch self {
        case let .ignored(l), let .network(_, l), let .hide(_, l), let .unsupported(_, l): l
        }
    }
}

/// Was aus einer Zeile geworden ist. Die Summe aller Schicksale ist die Zahl der Zeilen, sonst bricht die Pipeline ab.
public enum Fate: String, CaseIterable, Hashable, Sendable, Comparable {
    /// Kommentar, Kopf, Leerzeile.
    case ignored
    /// steckt in mindestens einer Regel der Ausgabe (auch gebündelt oder als Ausnahme)
    case converted
    /// wurde mit einer anderen Zeile derselben Wirkung zusammengefasst und trägt nichts Eigenes bei (gleiche Zeile zweimal)
    case duplicate
    /// ein übergeordneter Host mit gleichen oder weniger Einschränkungen sperrt schon (oder `$popup` ist gedeckt)
    case covered
    /// durch `$badfilter` aufgehoben, auch die `$badfilter`-Zeile selbst
    case cancelledByBadfilter
    /// in andere Regeln verrechnet (`#@#`, `$specifichide`), erzeugt selbst keine Regel
    case applied
    /// nicht unterstützt (siehe `Reason`)
    case unsupported
    /// Selektor bei der Prüfung durchgefallen
    case invalidSelector

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}
