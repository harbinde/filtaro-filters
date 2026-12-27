import FilterModel
import SafariRules

/// Fehler, die den Lauf abbrechen. Zeilen, die nicht gehen, sind nie ein Fehler, sie zählen als Schicksal.
public enum ConverterError: Error, Equatable, Sendable, CustomStringConvertible {
    /// Eine Extension, die nur Netzwerkregeln enthalten darf, bekäme Ausblendregeln. Ihre Abschlussregel würde sie aufheben.
    case hideRulesInNetworkOnlyExtension(ContentBlockerExtension)
    case unbalanced(lines: Int, fates: Int)
    case internalInconsistency(String)

    public var description: String {
        switch self {
        case let .hideRulesInNetworkOnlyExtension(e): "Ausblendregeln in \(e.targetName), das nur Netzwerkregeln enthalten darf"
        case let .unbalanced(lines, fates): "Bilanz geht nicht auf: \(lines) Zeilen, \(fates) Schicksale"
        case let .internalInconsistency(what): "Umwandler widerspricht sich: \(what)"
        }
    }
}

/// Eine Quelle samt Auftrag.
public struct ConverterInput: Sendable {
    public let lines: [ParsedLine]
    public let plan: ExtensionPlan
    public init(lines: [ParsedLine], plan: ExtensionPlan) {
        self.lines = lines
        self.plan = plan
    }
}

/// Was sich hinter dem Schicksal der Zeilen verbirgt und in den Bericht gehört. Zählt Vorgänge, nicht Zeilen, und geht
/// darum nicht in die Bilanz ein.
public enum ConverterNote: String, CaseIterable, Sendable, Comparable {
    /// Zeilen, deren Typ `object`, `webrtc` oder `webbundle` wegfiel; die übrigen Typen gelten.
    case droppedTypes
    /// `$popup`-Zeilen, die mit der Sperre desselben Auslösers eine Regel wurden.
    case mergedPopups
    /// `$popup`-Zeilen, deren Host zusätzlich als Seite gesperrt ist, damit auch Links und Weiterleitungen in neue Tabs enden.
    case popupsAsDocuments
    /// Selektoren mit verschachteltem `:has()`, umgeschrieben oder abgelehnt.
    case nestedHasRewritten, nestedHasRejected
    /// Selektoren mit unbekannter Pseudoklasse, je in einer eigenen Regel.
    case isolatedSelectors
    /// `#@#`-Zeilen, die nirgends etwas ändern.
    case exceptionsWithoutCounterpart
    /// Ausblendregeln, die nur wegen einer Ausnahme auf einer Subdomain verankert sind.
    case anchoredHides
    /// `domain=a|~sub.a`: dahinter eine Ausnahme, die auf `sub.a` jede Sperre derselben Adresse aufhebt.
    case liftedSubdomains
    /// Netzwerk-Ausnahmen, die in eine fremde Extension kopiert wurden (Zeilen je Ziel).
    case copiedExceptions
    /// Ausnahmen, die in einem Ziel nur einen Randfall aufheben könnten und darum nicht kopiert sind (Zeilen je Ziel): eine
    /// Ausnahme für einen ganzen Host gegen Sperren ohne Host, oder gegen eine Sperre, die nur auf anderen Websites gilt.
    case exceptionsNotCopied

    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Ergebnis samt Bericht. `conversion` ist das, was der Vertrag verlangt.
public struct DetailedConversion: Sendable {
    public let conversion: Conversion
    public let notes: [ConverterNote: Int]
    /// Schicksal jeder Zeile, in der Reihenfolge der Eingabe.
    public let lineFates: [Fate]
}

extension ConverterSettings {
    func parts(of blocker: ContentBlockerExtension) -> Int { max(1, networkParts[blocker] ?? 1) }
}
