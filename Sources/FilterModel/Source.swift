/// Kennung einer Filterliste, etwa `easylist`. Klein geschrieben, ohne Leerzeichen und ohne `@`
/// (das `@` trennt in `PartID` die Quelle von der Extension).
public struct SourceID: RawRepresentable, Hashable, Sendable, Comparable, Codable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { rawValue = value }
    public var description: String { rawValue }
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
}

/// Eine Zeile einer Liste, so wie sie in der Datei steht. Ohne Zeilenende, sonst unverändert (kein Trimmen,
/// kein Kleinschreiben). `number` zählt ab 1 in der Datei der Quelle, damit Meldungen auf die Zeile zeigen.
public struct SourceLine: Hashable, Sendable {
    public let source: SourceID
    public let number: Int
    public let text: String

    public init(source: SourceID, number: Int, text: String) {
        self.source = source
        self.number = number
        self.text = text
    }
}
