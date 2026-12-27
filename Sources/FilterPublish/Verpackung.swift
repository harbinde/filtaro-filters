import Compression
import CryptoKit
import Foundation

/// Packen und Entpacken der Teil-Dateien: rohes Deflate (RFC 1951), also das, was `NSData.compressed(using: .zlib)` schreibt und
/// `NSData.decompressed(using: .zlib)` in der App liest. Kein Kopf, keine Prüfsumme: Die Prüfsumme steht im Manifest.
public enum Verpackung {
    public static func packe(_ daten: Data) throws -> Data {
        try (daten as NSData).compressed(using: .zlib) as Data
    }

    /// Entpackt mit fester Obergrenze (Schutz vor einer Zip-Bombe). Wirft, wenn mehr herauskäme.
    public static func entpacke(_ gepackt: Data, hoechstens: Int) throws -> Data {
        var offset = 0
        let filter = try InputFilter(.decompress, using: .zlib) { (laenge: Int) -> Data? in
            guard offset < gepackt.count else { return nil }
            let ende = min(offset + laenge, gepackt.count)
            defer { offset = ende }
            return gepackt[offset..<ende]
        }
        var out = Data()
        while let stueck = try filter.readData(ofLength: 1 << 20) {
            out.append(stueck)
            if out.count > hoechstens { throw PublishFehler.zuGross(hoechstens) }
        }
        return out
    }

    public static func sha256(_ daten: Data) -> String {
        SHA256.hash(data: daten).map { String(format: "%02x", $0) }.joined()
    }
}

public enum PublishFehler: Error, CustomStringConvertible {
    case zuGross(Int)
    case schluessel(String)
    case nachpruefung(String)
    case vergleich([Befund])
    case ungueltig(String)

    public var description: String {
        switch self {
        case let .zuGross(n): "Entpackt mehr als \(n) Bytes"
        case let .schluessel(s): "Schlüssel: \(s)"
        case let .nachpruefung(s): "Nachprüfung der Ausgabe: \(s)"
        case let .vergleich(b): "Vergleich mit der letzten Ausgabe: " + b.map(\.text).joined(separator: "; ")
        case let .ungueltig(s): s
        }
    }
}
