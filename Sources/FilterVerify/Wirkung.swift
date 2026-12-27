import FilterConvert
import FilterModel
import FilterSource
import FilterSyntax
import Foundation
import SafariRules
import WebKit

/// Ein Wirkungsfall: Was soll auf einer Seite gesperrt, erlaubt oder ausgeblendet sein, und was war es?
public struct WirkungsFall: Sendable, Equatable {
    public let nummer: Int
    public let name: String
    public let erwartet: String
    public let tatsaechlich: String
    public var ok: Bool { erwartet == tatsaechlich }
}

/// Die festen Wirkungsfälle: eine kleine, selbst geschriebene Liste läuft durch dieselbe
/// Kette wie die echten Listen (zerlegen, umwandeln, zusammensetzen, kompilieren) und wird dann in einer WKWebView gegen einen
/// lokalen Server geprüft. 30 Fälle: 21 mit Regeln, 9 Gegenproben ohne Regeln. Ein Fall, der auch ohne Regeln bestünde, ist keiner.
public enum Wirkung {
    /// Die Listen der Fälle. Eigener Text, keine fremden Zeilen.
    static let werbung = """
        ! Wirkungsfaelle: Werbung
        ||ads.localhost^
        ||127.0.0.1^$third-party,script
        /banner/ad.png
        @@/ok/frei.png$image
        ||imp.localhost^$important
        @@||imp.localhost^
        ||dom.localhost^$domain=seite.localhost
        @@||ok.localhost^$generichide
        ##.werbebanner
        ##.gesponsert
        seite.localhost##.seitenbanner
        ok.localhost##.okbanner
        seite.localhost#@#.gesponsert
        """
    static let tracker = """
        ! Wirkungsfaelle: Tracker
        ||track.localhost^$third-party
        """

    static let seitenName = "seite.localhost"
    static let okName = "ok.localhost"

    /// Die Seite aller Fälle. `{{P}}` ist der Port des Servers.
    static let seite = """
        <!doctype html><meta charset="utf-8"><title>wirkung</title>
        <body>
        <div id="h-werbebanner" class="werbebanner">Werbung</div>
        <div id="h-seitenbanner" class="seitenbanner">Seite</div>
        <div id="h-okbanner" class="okbanner">Ok</div>
        <div id="h-gesponsert" class="gesponsert">Gesponsert</div>
        <div id="h-neutral" class="nuetzlich">Inhalt</div>
        <img id="i-ads" src="http://ads.localhost:{{P}}/res/a.png">
        <img id="i-adsok" src="http://ads.localhost:{{P}}/ok/frei.png">
        <img id="i-fremd" src="http://127.0.0.1:{{P}}/res/b.png">
        <img id="i-eigen" src="/res/e.png">
        <img id="i-track" src="http://track.localhost:{{P}}/res/t.png">
        <img id="i-banner" src="/res/banner/ad.png">
        <img id="i-imp" src="http://imp.localhost:{{P}}/res/i.png">
        <img id="i-dom" src="http://dom.localhost:{{P}}/res/d.png">
        <script src="http://127.0.0.1:{{P}}/res/fremd.js"></script>
        <script src="/res/eigen.js"></script>
        <script src="http://ads.localhost:{{P}}/res/adsskript.js"></script>
        <script src="http://track.localhost:{{P}}/res/trackskript.js"></script>
        </body>
        """

    private static let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private static let ids = ["h-werbebanner", "h-seitenbanner", "h-okbanner", "h-gesponsert", "h-neutral"]
    private static let bilder = ["i-ads", "i-adsok", "i-fremd", "i-eigen", "i-track", "i-banner", "i-imp", "i-dom"]

    /// Läuft die ganze Kette und prüft die Fälle. Wirft, wenn die Kette selbst scheitert (zum Beispiel eine Datei nicht kompiliert).
    public static func laufen(pruefer: any SelectorVerifying) async throws -> [WirkungsFall] {
        let ziele: [ContentBlockerExtension] = [.ads, .privacy, .regional]
        func eingabe(_ name: String, _ text: String, _ home: ContentBlockerExtension) -> ConverterInput {
            let id = SourceID(name)
            return ConverterInput(
                lines: FilterSyntax.parse(text: text, source: id),
                plan: ExtensionPlan(
                    source: id, home: home, exceptionTargets: ziele.filter { $0 != home },
                    hideExceptionTargets: ziele.filter { $0 != home && $0 != .ads && $0 != .privacy }, selectorVerifier: pruefer))
        }
        let umgewandelt = try await ListConverter.convertAll([eingabe("wk-ads", werbung, .ads), eingabe("wk-privacy", tracker, .privacy)])
        let teile = umgewandelt.flatMap(\.conversion.parts)
        var dateien: [Data] = []
        for einheit in Zusammensetzer.einheiten(teile) where einheit.istAlles {
            dateien.append(try Zusammensetzer.baue(einheit, aus: teile).data)
        }
        return try await pruefeSeiten(dateien)
    }

    @MainActor
    static func pruefeSeiten(_ dateien: [Data]) async throws -> [WirkungsFall] {
        let portBox = PortBox()
        let seitenText = seite
        let server = try LokalerServer { host, pfad in
            if pfad == "/seite.html" { return .text(seitenText.replacingOccurrences(of: "{{P}}", with: String(portBox.wert)), typ: "text/html; charset=utf-8") }
            if pfad.hasSuffix(".png") { return HTTPAntwort(typ: "image/png", body: png) }
            if pfad.hasPrefix("/res/"), pfad.hasSuffix(".js") {
                let flag = pfad.dropFirst(5).dropLast(3)
                return .text("window.beobachtung = window.beobachtung || {}; window.beobachtung.\(flag) = true;", typ: "application/javascript")
            }
            return nil
        }
        defer { server.stop() }
        portBox.wert = server.port

        let ordner = FileManager.default.temporaryDirectory.appendingPathComponent("filtaro-wirkung-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: ordner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ordner) }
        guard let store = WKContentRuleListStore(url: ordner) else { throw VerifyFehler.kompilierung("Store nicht anlegbar") }
        var listen: [WKContentRuleList] = []
        for (i, d) in dateien.enumerated() {
            do {
                guard let l = try await store.compileContentRuleList(forIdentifier: "w\(i)", encodedContentRuleList: String(decoding: d, as: UTF8.self)) else {
                    throw VerifyFehler.kompilierung("Wirkungsfälle: Datei \(i) ergab keine Liste")
                }
                listen.append(l)
            } catch let e as VerifyFehler { throw e } catch { throw VerifyFehler.kompilierung("Wirkungsfälle: Datei \(i): \(error)") }
        }

        let a = try await beobachte(host: seitenName, port: server.port, listen: listen)
        let b = try await beobachte(host: okName, port: server.port, listen: listen)
        let c = try await beobachte(host: seitenName, port: server.port, listen: [])

        var faelle: [WirkungsFall] = []
        func fall(_ name: String, _ erwartet: String, _ ist: String) {
            faelle.append(WirkungsFall(nummer: faelle.count + 1, name: name, erwartet: erwartet, tatsaechlich: ist))
        }
        func sicht(_ o: Beobachtung, _ id: String) -> String { o.sichtbar[id] == true ? "sichtbar" : "ausgeblendet" }
        func bild(_ o: Beobachtung, _ id: String) -> String { o.bild[id] == true ? "geladen" : "gesperrt" }
        func skript(_ o: Beobachtung, _ n: String) -> String { o.skripte.contains(n) ? "geladen" : "gesperrt" }

        fall("allgemeine Ausblendregel", "ausgeblendet", sicht(a, "h-werbebanner"))
        fall("Ausblendregel nur für diese Website", "ausgeblendet", sicht(a, "h-seitenbanner"))
        fall("Selektor-Ausnahme `#@#`", "sichtbar", sicht(a, "h-gesponsert"))
        fall("neutraler Inhalt bleibt", "sichtbar", sicht(a, "h-neutral"))
        fall("Sperre eines Hosts: Bild", "gesperrt", bild(a, "i-ads"))
        fall("Sperre eines Hosts: Skript", "gesperrt", skript(a, "adsskript"))
        fall("Ausnahme für einen Pfad", "geladen", bild(a, "i-adsok"))
        fall("Skript-Sperre lässt Bilder des Hosts", "geladen", bild(a, "i-fremd"))
        fall("Skript-Sperre mit third-party", "gesperrt", skript(a, "fremd"))
        fall("eigenes Bild bleibt", "geladen", bild(a, "i-eigen"))
        fall("eigenes Skript bleibt", "geladen", skript(a, "eigen"))
        fall("Tracker-Sperre: Bild", "gesperrt", bild(a, "i-track"))
        fall("Tracker-Sperre: Skript", "gesperrt", skript(a, "trackskript"))
        fall("Pfadmuster ohne Host", "gesperrt", bild(a, "i-banner"))
        fall("`$important` trotz Ausnahme", "gesperrt", bild(a, "i-imp"))
        fall("`$domain=` auf der genannten Website", "gesperrt", bild(a, "i-dom"))
        fall("`$generichide`: allgemeine Regel aufgehoben", "sichtbar", sicht(b, "h-werbebanner"))
        fall("`$generichide` lässt Regeln der Website", "ausgeblendet", sicht(b, "h-okbanner"))
        fall("`$domain=` auf einer anderen Website", "geladen", bild(b, "i-dom"))
        fall("Host bleibt auf anderer Website gesperrt", "gesperrt", bild(b, "i-ads"))
        fall("Regel einer anderen Website wirkt nicht", "sichtbar", sicht(b, "h-seitenbanner"))
        fall("ohne Regeln: allgemeine Regel", "sichtbar", sicht(c, "h-werbebanner"))
        fall("ohne Regeln: Regel der Website", "sichtbar", sicht(c, "h-seitenbanner"))
        fall("ohne Regeln: Bild des Werbehosts", "geladen", bild(c, "i-ads"))
        fall("ohne Regeln: Skript des Werbehosts", "geladen", skript(c, "adsskript"))
        fall("ohne Regeln: fremdes Skript", "geladen", skript(c, "fremd"))
        fall("ohne Regeln: Bild des Trackers", "geladen", bild(c, "i-track"))
        fall("ohne Regeln: Pfadmuster", "geladen", bild(c, "i-banner"))
        fall("ohne Regeln: `$important`", "geladen", bild(c, "i-imp"))
        fall("ohne Regeln: `$domain=`", "geladen", bild(c, "i-dom"))
        return faelle
    }

    struct Beobachtung {
        var sichtbar: [String: Bool]
        var bild: [String: Bool]
        var skripte: Set<String>
    }

    @MainActor
    private static func beobachte(host: String, port: UInt16, listen: [WKContentRuleList]) async throws -> Beobachtung {
        let konfiguration = WKWebViewConfiguration()
        konfiguration.websiteDataStore = .nonPersistent()
        for l in listen { konfiguration.userContentController.add(l) }
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 800, height: 600), configuration: konfiguration)
        let lader = SeitenLader()
        web.navigationDelegate = lader
        defer { web.navigationDelegate = nil }
        try await lader.lade(web, URL(string: "http://\(host):\(port)/seite.html")!)
        var fertig = false
        for _ in 0..<100 {
            if try await web.evaluateJavaScript("document.readyState === 'complete' && Array.from(document.images).every(i => i.complete)") as? Bool == true {
                fertig = true
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard fertig else { throw VerifyFehler.seite("Wirkungsseite wurde nicht fertig") }
        let skript = """
            (() => {
              const sichtbar = {}; for (const id of \(json(ids))) { const e = document.getElementById(id); sichtbar[id] = !!e && getComputedStyle(e).display !== 'none'; }
              const bild = {}; for (const id of \(json(bilder))) { const e = document.getElementById(id); bild[id] = !!e && e.complete && e.naturalWidth > 0; }
              return JSON.stringify({ sichtbar, bild, skripte: Object.keys(window.beobachtung || {}) });
            })()
            """
        guard let text = try await web.evaluateJavaScript(skript) as? String,
              let objekt = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        else { throw VerifyFehler.seite("Wirkungsseite lieferte keine Beobachtung") }
        return Beobachtung(
            sichtbar: objekt["sichtbar"] as? [String: Bool] ?? [:], bild: objekt["bild"] as? [String: Bool] ?? [:],
            skripte: Set(objekt["skripte"] as? [String] ?? []))
    }

    private static func json(_ liste: [String]) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: liste)) ?? Data("[]".utf8), as: UTF8.self)
    }
}

private final class PortBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _wert: UInt16 = 0
    var wert: UInt16 {
        get { lock.lock(); defer { lock.unlock() }; return _wert }
        set { lock.lock(); _wert = newValue; lock.unlock() }
    }
}
