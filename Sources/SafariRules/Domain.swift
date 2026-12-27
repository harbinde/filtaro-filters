import Foundation

/// Eine Domain in der Form, die Safari in `if-domain` und `unless-domain` verlangt:
/// klein, ASCII oder Punycode, ohne Schema, Pfad, Port und Punkt am Ende.
/// `*example.com` trifft Domain und Subdomains, `example.com` nur die Domain.
/// Ein `www.` am Anfang wird nicht entfernt: Wer «samt Subdomains» will, setzt `includeSubdomains`.
public struct Domain: Hashable, Sendable, Comparable, CustomStringConvertible {
    /// Der Rechnername in ASCII (Punycode) oder die IPv4-Adresse, ohne Stern.
    public let host: String
    public let includeSubdomains: Bool

    /// Der Wert für Safari: `*host` oder `host`.
    public var safariValue: String { includeSubdomains ? "*" + host : host }
    public var description: String { safariValue }
    public var isIPAddress: Bool { Domain.isIPv4(host) }

    /// Normalisiert aus Eingaben wie `https://www.Zürich.ch:8080/pfad?x#y`, `*.example.com` oder `Example.COM.`.
    /// Ein Stern am Anfang (`*` oder `*.`) oder `includeSubdomains` schaltet «samt Subdomains» ein.
    /// IP-Adressen kennen keine Subdomains: `includeSubdomains` wird dort ignoriert, ein Stern in der Eingabe abgelehnt.
    public init(_ input: String, includeSubdomains: Bool = false) throws {
        func fail(_ problem: DomainProblem) -> RuleError { .invalidDomain(input: input, problem: problem) }
        var text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { throw fail(.empty) }

        if let range = text.range(of: "://") {
            let scheme = text[text.startIndex..<range.lowerBound]
            guard let first = scheme.unicodeScalars.first, first.isASCII, first.properties.isAlphabetic,
                  scheme.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || "0123456789+-.".unicodeScalars.contains($0)) })
            else { throw fail(.invalidScheme) }
            text = String(text[range.upperBound...])
        } else if text.hasPrefix("//") {
            text = String(text.dropFirst(2))
        }
        if let end = text.firstIndex(where: { "/?#".contains($0) }) { text = String(text[..<end]) }
        if let at = text.lastIndex(of: "@") { text = String(text[text.index(after: at)...]) }
        if text.hasPrefix("[") { throw fail(.ipv6NotSupported) }
        if let colon = text.lastIndex(of: ":") {
            let port = text[text.index(after: colon)...]
            guard port.allSatisfy({ $0.isASCII && $0.isNumber }), port.count <= 5 else { throw fail(.invalidPort) }
            text = String(text[..<colon])
        }
        if text.contains(":") { throw fail(.ipv6NotSupported) }

        text = text.replacingOccurrences(of: "\u{3002}", with: ".")
        text = text.precomposedStringWithCanonicalMapping.lowercased().precomposedStringWithCanonicalMapping
        if text.hasSuffix(".") { text.removeLast() }

        var wildcard = includeSubdomains
        var hadStar = false
        if text.hasPrefix("*.") { text.removeFirst(2); hadStar = true } else if text.hasPrefix("*") { text.removeFirst(); hadStar = true }
        if hadStar { wildcard = true }
        if text.isEmpty { throw fail(.empty) }
        if text.contains("*") { throw fail(.invalidCharacters) }

        if Domain.isIPv4(text) {
            if hadStar { throw fail(.wildcardNotAllowed) }
            self.host = text
            self.includeSubdomains = false
            return
        }
        let labels = text.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if labels.contains(where: \.isEmpty) { throw fail(.invalidLabel("")) }
        if labels.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) && labels.count > 1 {
            throw fail(.invalidIPAddress)
        }
        var ascii: [String] = []
        for label in labels {
            ascii.append(try Domain.asciiLabel(label, input: input))
        }
        let joined = ascii.joined(separator: ".")
        if joined.utf8.count > 253 { throw fail(.tooLong) }
        if ascii.count < 2 && joined != "localhost" { throw fail(.needsDot) }
        if let last = ascii.last, last.allSatisfy({ $0.isASCII && $0.isNumber }) { throw fail(.numericTopLevel) }
        self.host = joined
        self.includeSubdomains = wildcard
    }

    /// Mehrere Eingaben auf einmal. Wirft beim ersten Fehler.
    public static func list(_ inputs: [String], includeSubdomains: Bool = false) throws -> [Domain] {
        try inputs.map { try Domain($0, includeSubdomains: includeSubdomains) }
    }

    public static func < (lhs: Domain, rhs: Domain) -> Bool { lhs.safariValue < rhs.safariValue }

    private static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard (1...3).contains(part.count), part.allSatisfy({ $0.isASCII && $0.isNumber }),
                  part == "0" || !part.hasPrefix("0"), let value = Int(part) else { return false }
            return value <= 255
        }
    }

    private static func asciiLabel(_ label: String, input: String) throws -> String {
        func fail() -> RuleError { .invalidDomain(input: input, problem: .invalidLabel(label)) }
        var result = label
        if !label.unicodeScalars.allSatisfy(\.isASCII) {
            for scalar in label.unicodeScalars where scalar.isASCII {
                if !(scalar.properties.isAlphabetic || ("0123456789-".unicodeScalars.contains(scalar))) { throw fail() }
            }
            for scalar in label.unicodeScalars where !scalar.isASCII {
                switch scalar.properties.generalCategory {
                case .lowercaseLetter, .uppercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
                     .nonspacingMark, .spacingMark, .decimalNumber: break
                default: throw fail()
                }
            }
            guard let encoded = Punycode.encode(label) else { throw fail() }
            result = "xn--" + encoded
        }
        guard !result.isEmpty, result.utf8.count <= 63,
              !result.hasPrefix("-"), !result.hasSuffix("-"),
              result.utf8.allSatisfy({ ($0 >= 97 && $0 <= 122) || ($0 >= 48 && $0 <= 57) || $0 == 45 })
        else { throw fail() }
        return result
    }
}
