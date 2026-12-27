/// Die 8 Content Blocker. Eine Kategorie kann später mehrere Extensions haben (etwa `CB-Ads-2`).
public enum ContentBlockerExtension: String, CaseIterable, Sendable, Hashable, Codable {
    case ads, regional, privacy, cookies, annoyances, social, security, custom

    /// Kurzname.
    public var id: String { rawValue }

    /// Name des Targets, zum Beispiel `CB-Ads`.
    public var targetName: String { "CB-\(rawValue.prefix(1).uppercased())\(rawValue.dropFirst())" }

    /// Dateiname der Regeln.
    public var ruleFileName: String { "\(rawValue).json" }
}
