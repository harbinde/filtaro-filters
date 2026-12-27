import CryptoKit
import Foundation

/// Ed25519 mit CryptoKit. Der private Schlüssel kommt nur aus einer Umgebungsvariable oder einer Datei ausserhalb des Repos und
/// wird nie ausgegeben, geloggt oder in den Bericht geschrieben.
public struct Signierer: Sendable {
    private let schluessel: Curve25519.Signing.PrivateKey
    /// Kennung im Manifest, etwa `2027a`.
    public let kennung: String

    public var oeffentlich: Curve25519.Signing.PublicKey { schluessel.publicKey }
    /// Öffentlicher Schlüssel als Base64 (32 Bytes), so, wie die App ihn enthält.
    public var oeffentlichBase64: String { schluessel.publicKey.rawRepresentation.base64EncodedString() }

    public init(rohBase64 text: String, kennung: String) throws {
        guard let d = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)), d.count == 32 else {
            throw PublishFehler.schluessel("erwartet 32 Bytes in Base64")
        }
        do { schluessel = try Curve25519.Signing.PrivateKey(rawRepresentation: d) } catch { throw PublishFehler.schluessel("unbrauchbar") }
        self.kennung = kennung
    }

    /// Aus `FILTARO_SIGNING_KEY` (Base64) oder der Datei, die `FILTARO_SIGNING_KEY_FILE` nennt, oder dem angegebenen Pfad.
    public static func ausUmgebung(kennung: String, datei: String? = nil, umgebung: [String: String] = ProcessInfo.processInfo.environment) throws -> Signierer {
        if let datei {
            return try Signierer(rohBase64: try String(contentsOfFile: datei, encoding: .utf8), kennung: kennung)
        }
        if let wert = umgebung["FILTARO_SIGNING_KEY"], !wert.isEmpty { return try Signierer(rohBase64: wert, kennung: kennung) }
        if let pfad = umgebung["FILTARO_SIGNING_KEY_FILE"], !pfad.isEmpty {
            return try Signierer(rohBase64: try String(contentsOfFile: pfad, encoding: .utf8), kennung: kennung)
        }
        throw PublishFehler.schluessel("weder FILTARO_SIGNING_KEY noch FILTARO_SIGNING_KEY_FILE gesetzt")
    }

    /// Ein Wegwerfschlüssel für Tests. Der private Teil geht an `dateiPrivat` (nur der Besitzer darf lesen), der öffentliche an
    /// `dateiOeffentlich`. Liegt dort schon ein Schlüssel, bleibt er: Wer die Ausgabe prüft, braucht für mehrere Läufe denselben.
    public static func wegwerfschluessel(kennung: String, dateiPrivat: URL, dateiOeffentlich: URL) throws -> Signierer {
        if let vorhanden = try? String(contentsOf: dateiPrivat, encoding: .utf8), let s = try? Signierer(rohBase64: vorhanden, kennung: kennung) {
            try Data(s.oeffentlichBase64.utf8).write(to: dateiOeffentlich)
            return s
        }
        let neu = Curve25519.Signing.PrivateKey()
        let text = neu.rawRepresentation.base64EncodedString()
        try FileManager.default.createDirectory(at: dateiPrivat.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: dateiPrivat.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600])
        try Data(neu.publicKey.rawRepresentation.base64EncodedString().utf8).write(to: dateiOeffentlich)
        return try Signierer(rohBase64: text, kennung: kennung)
    }

    /// Unterschrift über genau diese Bytes, als Base64 ohne Zeilenende (64 Bytes).
    public func signiere(_ daten: Data) throws -> String {
        try schluessel.signature(for: daten).base64EncodedString()
    }

    public static func pruefe(signatur: String, ueber daten: Data, oeffentlich: String) -> Bool {
        guard let s = Data(base64Encoded: signatur.trimmingCharacters(in: .whitespacesAndNewlines)), s.count == 64,
              let k = Data(base64Encoded: oeffentlich.trimmingCharacters(in: .whitespacesAndNewlines)),
              let schluessel = try? Curve25519.Signing.PublicKey(rawRepresentation: k)
        else { return false }
        return schluessel.isValidSignature(s, for: daten)
    }
}
