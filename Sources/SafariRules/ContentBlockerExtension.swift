/// Die acht Fächer der Pipeline (`extension` im Manifest). Die App zeigt Safari nur noch
/// vier Erweiterungen (`ads`, `regional`, `privacy`, `security`) und kennt die acht Namen als `FilterCompartment`. Die Pipeline schreibt weiter acht Fächer,
/// jeden Teil mit seinem Fach, und Builds bis 11 laden weiter wie bisher. Darum bleibt der Typ hier bei acht Fällen unter seinem alten Namen, damit
/// Regelmodell (`RuleBuilder`, `RuleError`), Umwandlung, Verifikation und Veröffentlichung unverändert bleiben.
///
/// Ändert sich die Liste der Fächer, ändert sie sich in der App und hier zugleich.
public enum ContentBlockerExtension: String, CaseIterable, Sendable, Hashable, Codable {
    case ads, regional, privacy, cookies, annoyances, social, security, custom

    /// Kurzname.
    public var id: String { rawValue }

    /// Name des Targets, zum Beispiel `CB-Ads`.
    public var targetName: String { "CB-\(rawValue.prefix(1).uppercased())\(rawValue.dropFirst())" }

    /// Dateiname der Regeln.
    public var ruleFileName: String { "\(rawValue).json" }
}
