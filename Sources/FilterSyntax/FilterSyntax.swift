import FilterModel

/// Stufe «zerlegen»: Zerleger je Quellformat, Zeilen aus Text schneiden, Bilanz.
public enum FilterSyntax {
    public static let stage = Stage.parse
    public static let isBuilt = true

    /// Der Zerleger für das Format einer Quelle.
    public static func parser(for format: SourceFormat) -> any FilterParsing {
        switch format {
        case .abp: ABPFilterParser()
        case .hosts: HostsFilterParser()
        case .domainList: DomainListFilterParser()
        }
    }

    /// Schneidet den Text einer Liste in Zeilen. Zeilenende `\n`, `\r\n` und `\r`, eine Byte-Order-Mark am Anfang
    /// fällt weg, eine Zeile ohne Zeilenende am Schluss zählt mit, ein Zeilenende am Schluss erzeugt keine leere Zeile.
    /// Nummern zählen ab 1.
    public static func lines(of text: String, source: SourceID) -> [SourceLine] {
        var out: [SourceLine] = []
        var bytes = Array(text.utf8)
        if bytes.count >= 3, bytes[0] == 0xEF, bytes[1] == 0xBB, bytes[2] == 0xBF { bytes.removeFirst(3) }
        var start = 0
        var i = 0
        let n = bytes.count
        while i < n {
            let c = bytes[i]
            if c == 0x0A || c == 0x0D {
                out.append(SourceLine(source: source, number: out.count + 1, text: String(decoding: bytes[start..<i], as: UTF8.self)))
                if c == 0x0D, i + 1 < n, bytes[i + 1] == 0x0A { i += 1 }
                start = i + 1
            }
            i += 1
        }
        if start < n {
            out.append(SourceLine(source: source, number: out.count + 1, text: String(decoding: bytes[start..<n], as: UTF8.self)))
        }
        return out
    }

    /// Alle Zeilen **einer Datei**. Blöcke mit `!#if`, die für Safari nicht gelten, werden `ignored`. Die Bedingung reicht
    /// höchstens bis zum Ende von `lines`, darum jede Datei einer Quelle einzeln zerlegen.
    public static func parse(_ lines: [SourceLine], format: SourceFormat = .abp) -> [ParsedLine] {
        let parser = parser(for: format)
        guard format == .abp else { return lines.map { parser.parse($0) } }
        return zip(lines, Preprocessor.active(lines)).map { $1 ? parser.parse($0) : .ignored($0) }
    }

    public static func parse(text: String, source: SourceID, format: SourceFormat = .abp) -> [ParsedLine] {
        parse(lines(of: text, source: source), format: format)
    }
}

/// Bilanz des Zerlegens: Die Summe der vier Arten ist die Zahl der Zeilen.
public struct ParseBilanz: Sendable, Equatable {
    public private(set) var lines = 0
    public private(set) var ignored = 0
    public private(set) var network = 0
    public private(set) var hide = 0
    public private(set) var unsupported = 0
    /// Grund (`Reason.code`) zu Zahl der Zeilen.
    public private(set) var reasons: [String: Int] = [:]

    public init() {}

    public init(_ parsed: [ParsedLine]) {
        for p in parsed { add(p) }
    }

    public mutating func add(_ p: ParsedLine) {
        lines += 1
        switch p {
        case .ignored: ignored += 1
        case .network: network += 1
        case .hide: hide += 1
        case let .unsupported(reason, _):
            unsupported += 1
            reasons[reason.code, default: 0] += 1
        }
    }

    public mutating func merge(_ other: ParseBilanz) {
        lines += other.lines; ignored += other.ignored; network += other.network; hide += other.hide; unsupported += other.unsupported
        for (k, v) in other.reasons { reasons[k, default: 0] += v }
    }

    public var isBalanced: Bool { ignored + network + hide + unsupported == lines && reasons.values.reduce(0, +) == unsupported }

    /// Die häufigsten Gründe, bei gleicher Zahl nach Code geordnet (damit der Bericht stabil ist).
    public func topReasons(_ count: Int = 10) -> [(code: String, count: Int)] {
        reasons.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(count).map { (code: $0.key, count: $0.value) }
    }
}
