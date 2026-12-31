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

    /// Der geltende Wert (Messung auf dem iPhone: 100'000 Regeln mit 17,8 MB luden 10 von 10 Mal): 70'000 Regeln, 15 MB je Datei.
    /// Nach der Messung auf dem iPad endgültig. App und Filter-Pipeline nehmen beide diesen.
    public static let standard = RuleBudget(totalRules: 70_000, maxMatchAllConditionalRules: 60_000, maxBytes: 15_000_000)
}
