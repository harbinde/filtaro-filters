import Darwin
import Foundation
import WebKit

/// Wie das Testkompilieren einer Regeldatei ausging.
public struct KompilierErgebnis: Sendable, Equatable {
    public enum Ausgang: Sendable, Equatable {
        case ok
        /// WebKit lehnt die Datei ab (`WKErrorDomain`), mit seiner Meldung.
        case fehler(String)
        /// Der Prozess brauchte länger als die Zeitgrenze und wurde beendet: eine Regel hängt den Compiler auf.
        case zeitgrenze
        /// Der Prozess stürzte ab oder liess sich nicht starten.
        case absturz(String)
    }

    public let ausgang: Ausgang
    public let dauer: Duration

    public init(ausgang: Ausgang, dauer: Duration) {
        self.ausgang = ausgang
        self.dauer = dauer
    }

    public var ok: Bool { ausgang == .ok }

    public var beschreibung: String {
        switch ausgang {
        case .ok: "kompiliert"
        case let .fehler(m): "WebKit lehnt ab: \(m)"
        case .zeitgrenze: "Zeitgrenze überschritten, Prozess beendet"
        case let .absturz(m): "Absturz: \(m)"
        }
    }
}

/// Kompiliert eine Regeldatei so, wie Safari es täte. Wirft nie: Auch ein Absturz oder Hänger ist ein Ergebnis.
public protocol RegelKompilierer: Sendable {
    func kompiliere(_ daten: Data, name: String) async -> KompilierErgebnis
}

/// Kompiliert im eigenen Prozess mit `WKContentRuleListStore`. Eine Regel, die WebKit aufhängt, hängt dann auch diesen Prozess auf:
/// für die Pipeline darum nur im Kindprozess (`ProzessKompilierer`), sonst für Tests und kleine Dateien.
public struct ImProzessKompilierer: RegelKompilierer {
    public init() {}

    public func kompiliere(_ daten: Data, name: String) async -> KompilierErgebnis {
        await Self.kompiliereAufMain(daten)
    }

    @MainActor static func kompiliereAufMain(_ daten: Data) async -> KompilierErgebnis {
        let uhr = ContinuousClock()
        let start = uhr.now
        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("filtaro-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        do { try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true) } catch {
            return KompilierErgebnis(ausgang: .absturz("Ordner: \(error)"), dauer: uhr.now - start)
        }
        guard let store = WKContentRuleListStore(url: ordner) else {
            return KompilierErgebnis(ausgang: .absturz("Store nicht anlegbar"), dauer: uhr.now - start)
        }
        do {
            let liste = try await store.compileContentRuleList(forIdentifier: "x", encodedContentRuleList: String(decoding: daten, as: UTF8.self))
            return KompilierErgebnis(ausgang: liste == nil ? .fehler("keine Liste") : .ok, dauer: uhr.now - start)
        } catch {
            return KompilierErgebnis(ausgang: .fehler((error as NSError).localizedDescription + " (\((error as NSError).code))"), dauer: uhr.now - start)
        }
    }
}

/// Kompiliert in einem eigenen Prozess mit Zeitgrenze. Der Kindprozess ist
/// `<programm> <argumente> <datei>`, er endet mit 0 bei Erfolg und mit 1 bei einer Ablehnung durch WebKit.
public struct ProzessKompilierer: RegelKompilierer {
    public let programm: URL
    public let argumente: [String]
    public let zeitgrenze: Duration
    public let arbeitsOrdner: URL

    public init(programm: URL, argumente: [String] = ["kompiliere-datei"], zeitgrenze: Duration = .seconds(60), arbeitsOrdner: URL) {
        self.programm = programm
        self.argumente = argumente
        self.zeitgrenze = zeitgrenze
        self.arbeitsOrdner = arbeitsOrdner
    }

    public func kompiliere(_ daten: Data, name: String) async -> KompilierErgebnis {
        let uhr = ContinuousClock()
        let start = uhr.now
        let sicher = String(name.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" })
        let datei = arbeitsOrdner.appendingPathComponent("kompilieren-\(sicher).json")
        let log = arbeitsOrdner.appendingPathComponent("kompilieren-\(sicher).log")
        do {
            try FileManager.default.createDirectory(at: arbeitsOrdner, withIntermediateDirectories: true)
            try daten.write(to: datei)
            FileManager.default.createFile(atPath: log.path, contents: nil)
        } catch {
            return KompilierErgebnis(ausgang: .absturz("Arbeitsordner: \(error)"), dauer: uhr.now - start)
        }
        defer { try? FileManager.default.removeItem(at: datei); try? FileManager.default.removeItem(at: log) }

        let lauf = KindLauf()
        let ausgang = await lauf.starte(programm: programm, argumente: argumente + [datei.path], log: log, zeitgrenze: zeitgrenze)
        return KompilierErgebnis(ausgang: ausgang, dauer: uhr.now - start)
    }
}

/// Ein Kindprozess mit Zeitgrenze. Nach der Grenze `SIGTERM`, nach zwei Sekunden `SIGKILL`.
private final class KindLauf: @unchecked Sendable {
    private let lock = NSLock()
    private var abgelaufen = false

    func starte(programm: URL, argumente: [String], log: URL, zeitgrenze: Duration) async -> KompilierErgebnis.Ausgang {
        let p = Process()
        p.executableURL = programm
        p.arguments = argumente
        guard let ausgabe = try? FileHandle(forWritingTo: log) else { return .absturz("Log nicht schreibbar") }
        defer { try? ausgabe.close() }
        p.standardOutput = ausgabe
        p.standardError = ausgabe
        p.standardInput = FileHandle.nullDevice
        return await withCheckedContinuation { (c: CheckedContinuation<KompilierErgebnis.Ausgang, Never>) in
            p.terminationHandler = { [self] proc in
                lock.lock(); let zeit = abgelaufen; lock.unlock()
                if zeit { c.resume(returning: .zeitgrenze); return }
                if proc.terminationReason == .uncaughtSignal { c.resume(returning: .absturz("Signal \(proc.terminationStatus)")); return }
                switch proc.terminationStatus {
                case 0: c.resume(returning: .ok)
                case 1: c.resume(returning: .fehler(Self.letzteZeile(log)))
                default: c.resume(returning: .absturz("Exit \(proc.terminationStatus): \(Self.letzteZeile(log))"))
                }
            }
            do { try p.run() } catch {
                p.terminationHandler = nil
                c.resume(returning: .absturz("Start: \(error)"))
                return
            }
            let pid = p.processIdentifier
            let (s, a) = zeitgrenze.components
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(Int(s) * 1000 + Int(a / 1_000_000_000_000_000))) { [self] in
                guard p.isRunning else { return }
                lock.lock(); abgelaufen = true; lock.unlock()
                p.terminate()
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(pid, SIGKILL) } }
            }
        }
    }

    static func letzteZeile(_ log: URL) -> String {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").last.map(String.init) ?? "ohne Meldung"
    }
}

/// Findet die Regel, an der das Kompilieren scheitert.
/// Gesucht wird die kürzeste Vorderseite der Regelliste, die schon scheitert; ihre letzte Regel ist die Verdächtige.
public enum Halbierer {
    public struct Fund: Sendable, Equatable {
        /// Stelle in der Liste, ab null.
        public let index: Int
        /// Die Regel als JSON.
        public let regel: String
        /// Scheitert die Regel auch allein? Sonst hängt der Fehler an ihrer Nachbarschaft.
        public let alleinFehlerhaft: Bool
        public let versuche: Int
    }

    public static func finde(in datei: Data, kompilierer: any RegelKompilierer, name: String) async -> Fund? {
        guard let objekt = try? JSONSerialization.jsonObject(with: datei) as? [Any], !objekt.isEmpty else { return nil }
        var versuche = 0
        func scheitert(_ n: Int, ab: Int = 0) async -> Bool {
            versuche += 1
            let teil = Array(objekt[ab..<n])
            guard let d = try? JSONSerialization.data(withJSONObject: teil, options: [.withoutEscapingSlashes]) else { return true }
            return !(await kompilierer.kompiliere(d, name: "\(name)-halbieren")).ok
        }
        guard await scheitert(objekt.count) else { return nil }
        var lo = 1, hi = objekt.count
        while lo < hi {
            let mitte = (lo + hi) / 2
            if await scheitert(mitte) { hi = mitte } else { lo = mitte + 1 }
        }
        let index = hi - 1
        let alleinFehlerhaft = await scheitert(hi, ab: index)
        let regel = (try? JSONSerialization.data(withJSONObject: objekt[index], options: [.withoutEscapingSlashes, .sortedKeys]))
            .map { String(decoding: $0, as: UTF8.self) } ?? "?"
        return Fund(index: index, regel: regel, alleinFehlerhaft: alleinFehlerhaft, versuche: versuche)
    }
}
