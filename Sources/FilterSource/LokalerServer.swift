import Darwin
import Foundation

/// Eine am Server angekommene Anfrage.
public struct HTTPAnfrage: Sendable, Equatable {
    /// Host-Kopfzeile ohne Port.
    public let host: String
    /// Pfad ohne Query.
    public let pfad: String
}

/// Antwort des lokalen Servers.
public struct HTTPAntwort: Sendable {
    public var status = 200
    public var typ = "text/plain; charset=utf-8"
    public var body: Data
    /// Ziel einer Weiterleitung (`Location`, dazu Status 302).
    public var ort: String?
    /// Länge, die der Kopf ankündigt. Ist sie grösser als `body`, bricht die Verbindung früh ab (abgeschnittene Datei).
    public var angekuendigteLaenge: Int?
    /// Wartezeit vor der Antwort.
    public var verzoegerung: Duration?

    public init(status: Int = 200, typ: String = "text/plain; charset=utf-8", body: Data = Data(), ort: String? = nil,
                angekuendigteLaenge: Int? = nil, verzoegerung: Duration? = nil) {
        self.status = status
        self.typ = typ
        self.body = body
        self.ort = ort
        self.angekuendigteLaenge = angekuendigteLaenge
        self.verzoegerung = verzoegerung
    }

    public static func text(_ s: String, typ: String = "text/plain; charset=utf-8") -> HTTPAntwort { HTTPAntwort(typ: typ, body: Data(s.utf8)) }
}

/// Kleiner HTTP-Server nur auf 127.0.0.1 mit freiem Port, ohne Abhängigkeit. Er merkt sich jede Anfrage und bedient jeden
/// Hostnamen, der auf die Loopback-Adresse zeigt. Dient dem Laden gegen vorhandene Dateien und den Wirkungsfällen.
public final class LokalerServer: @unchecked Sendable {
    public typealias Handler = @Sendable (_ host: String, _ pfad: String) -> HTTPAntwort?

    private let lock = NSLock()
    private var angekommen: [HTTPAnfrage] = []
    private var listenFD: Int32 = -1
    private let handler: Handler
    public private(set) var port: UInt16 = 0

    public init(handler: @escaping Handler) throws {
        self.handler = handler
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ServerFehler.start("socket: \(errno)") }
        var eins: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &eins, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &eins, socklen_t(MemoryLayout<Int32>.size))
        var adresse = sockaddr_in()
        adresse.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        adresse.sin_family = sa_family_t(AF_INET)
        adresse.sin_port = 0
        adresse.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
        let gebunden = withUnsafePointer(to: &adresse) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard gebunden == 0, listen(fd, 128) == 0 else {
            close(fd)
            throw ServerFehler.start("bind/listen: \(errno)")
        }
        var laenge = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &adresse) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &laenge) }
        }
        port = UInt16(bigEndian: adresse.sin_port)
        listenFD = fd
        let thread = Thread { [self] in annehmen(fd) }
        thread.name = "LokalerServer"
        thread.start()
    }

    deinit { stop() }

    public func stop() {
        lock.lock()
        let fd = listenFD
        listenFD = -1
        lock.unlock()
        if fd >= 0 { shutdown(fd, SHUT_RDWR); close(fd) }
    }

    /// Alle bisher angekommenen Anfragen in der Reihenfolge des Eintreffens.
    public var anfragen: [HTTPAnfrage] {
        lock.lock(); defer { lock.unlock() }
        return angekommen
    }

    public func vergiss() {
        lock.lock(); angekommen.removeAll(); lock.unlock()
    }

    private func annehmen(_ fd: Int32) {
        while true {
            let client = accept(fd, nil, nil)
            if client < 0 { return }
            var eins: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &eins, socklen_t(MemoryLayout<Int32>.size))
            DispatchQueue.global().async { [self] in bediene(client) }
        }
    }

    private func bediene(_ client: Int32) {
        defer { close(client) }
        var puffer = [UInt8]()
        var stueck = [UInt8](repeating: 0, count: 4096)
        while !Self.endetMitLeerzeile(puffer) {
            let n = read(client, &stueck, stueck.count)
            if n <= 0 { return }
            puffer.append(contentsOf: stueck[0..<n])
            if puffer.count > 65_536 { return }
        }
        let zeilen = String(decoding: puffer, as: UTF8.self).components(separatedBy: "\r\n")
        let teile = zeilen[0].split(separator: " ")
        guard teile.count >= 2 else { return }
        var pfad = String(teile[1])
        if let q = pfad.firstIndex(where: { $0 == "?" || $0 == "#" }) { pfad = String(pfad[..<q]) }
        var host = ""
        for zeile in zeilen.dropFirst() where zeile.lowercased().hasPrefix("host:") {
            host = zeile.dropFirst(5).trimmingCharacters(in: .whitespaces)
            if let c = host.lastIndex(of: ":") { host = String(host[..<c]) }
        }
        lock.lock(); angekommen.append(HTTPAnfrage(host: host, pfad: pfad)); lock.unlock()

        let antwort = handler(host, pfad) ?? HTTPAntwort(status: 404, body: Data("nicht gefunden".utf8))
        if let v = antwort.verzoegerung {
            let (s, a) = v.components
            Thread.sleep(forTimeInterval: Double(s) + Double(a) / 1e18)
        }
        let namen = [200: "OK", 302: "Found", 404: "Not Found", 500: "Internal Server Error", 503: "Service Unavailable"]
        let kopf = "HTTP/1.1 \(antwort.status) \(namen[antwort.status] ?? "Status")\r\nContent-Type: \(antwort.typ)\r\n"
            + (antwort.ort.map { "Location: \($0)\r\n" } ?? "")
            + "Content-Length: \(antwort.angekuendigteLaenge ?? antwort.body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        senden(client, Data(kopf.utf8) + antwort.body)
    }

    private func senden(_ client: Int32, _ daten: Data) {
        var rest = daten[...]
        while !rest.isEmpty {
            let n = rest.withUnsafeBytes { write(client, $0.baseAddress, min($0.count, 65_536)) }
            if n <= 0 { return }
            rest = rest.dropFirst(n)
        }
    }

    private static func endetMitLeerzeile(_ p: [UInt8]) -> Bool {
        p.count >= 4 && p[p.count - 4] == 13 && p[p.count - 3] == 10 && p[p.count - 2] == 13 && p[p.count - 1] == 10
    }
}

public enum ServerFehler: Error, CustomStringConvertible {
    case start(String)
    public var description: String { switch self { case let .start(s): "Server startet nicht: \(s)" } }
}
