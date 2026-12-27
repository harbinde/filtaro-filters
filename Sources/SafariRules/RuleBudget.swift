/// Budget je Content-Blocker-Extension.
public struct RuleBudget: Sendable, Hashable {
    /// Regeln gesamt je Extension (Arbeitswert).
    public let totalRules: Int
    /// Höchstens so viele Regeln mit alles treffendem `url-filter` und einer Bedingung.
    public let maxMatchAllConditionalRules: Int
    /// Grösse der Datei in Bytes. `nil` heisst: noch offen.
    public let maxBytes: Int?

    public var isBytesOpen: Bool { maxBytes == nil }

    public init(totalRules: Int, maxMatchAllConditionalRules: Int, maxBytes: Int?) {
        self.totalRules = totalRules
        self.maxMatchAllConditionalRules = maxMatchAllConditionalRules
        self.maxBytes = maxBytes
    }

    /// Der geltende Wert. App und Filter-Pipeline nehmen beide diesen.
    public static let standard = RuleBudget(totalRules: 70_000, maxMatchAllConditionalRules: 60_000, maxBytes: nil)
}
