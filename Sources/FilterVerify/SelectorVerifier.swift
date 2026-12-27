import FilterModel
import Foundation
import WebKit

/// Prüft Selektoren mit einer Wächterregel in einer `WKWebView`. Jeder Selektor einzeln:
/// Eine Liste mit einem ungültigen Teil wäre als Ganzes ungültig, und offene Klammern oder Kommentare schmuggeln sonst Regeln ein.
/// Braucht eine laufende Hauptschleife (`RunLoop.main` oder `dispatchMain`).
public struct WebKitSelectorVerifier: SelectorVerifying {
    /// So viele Selektoren je Aufruf des Skripts. Die Zeit ist kein Thema: 76'570 Selektoren brauchten 0,2 s.
    public var paketGroesse: Int

    public init(paketGroesse: Int = 1_000) { self.paketGroesse = max(1, paketGroesse) }

    public func invalid(in selectors: [String]) async throws -> Set<String> {
        if selectors.isEmpty { return [] }
        return try await Self.pruefe(selectors, paket: paketGroesse)
    }

    @MainActor private static func pruefe(_ selectors: [String], paket: Int) async throws -> Set<String> {
        let web = WKWebView(frame: .zero)
        defer { web.navigationDelegate = nil }
        let lader = SeitenLader()
        web.navigationDelegate = lader
        try await lader.ladeHTML(web, "<!doctype html><title>x</title>")
        var out: Set<String> = []
        for start in stride(from: 0, to: selectors.count, by: paket) {
            let teil = Array(selectors[start..<min(start + paket, selectors.count)])
            let ergebnis = try await web.callAsyncJavaScript(waechterSkript, arguments: ["selektoren": teil], in: nil, contentWorld: .defaultClient)
            // Eine Antwort, die kein Feld von Texten ist, gilt als «alles ungültig»: lieber zu viel weglassen als eine schlechte Regel durchlassen.
            out.formUnion(ergebnis as? [String] ?? teil)
        }
        return out
    }

    /// Die Wächterregel: gültig ist nur, was als genau eine Regel mit `display:none` zurückkommt und die Wächterregel dahinter heil lässt.
    static let waechterSkript = """
        return selektoren.filter(sel => {
          try {
            const s = new CSSStyleSheet();
            s.replaceSync(sel + "{display:none}\\n.waechter{color:red}");
            return !(s.cssRules.length === 2 && s.cssRules[0].style.display === "none" && s.cssRules[1].selectorText === ".waechter");
          } catch (e) { return true; }
        });
        """
}

/// Wartet, bis eine Navigation fertig ist.
@MainActor
final class SeitenLader: NSObject, WKNavigationDelegate {
    private var fortsetzung: CheckedContinuation<Void, Error>?

    func ladeHTML(_ web: WKWebView, _ html: String) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            fortsetzung = c
            web.loadHTMLString(html, baseURL: nil)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.fertig(VerifyFehler.zeitgrenze("Leere Seite für die Selektorprüfung lud nicht"))
            }
        }
    }

    func lade(_ web: WKWebView, _ url: URL, grenze: Duration = .seconds(15)) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            fortsetzung = c
            web.load(URLRequest(url: url))
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: grenze)
                self?.fertig(VerifyFehler.zeitgrenze("Laden von \(url) dauerte über \(grenze)"))
            }
        }
    }

    private func fertig(_ fehler: Error?) {
        guard let c = fortsetzung else { return }
        fortsetzung = nil
        if let fehler { c.resume(throwing: fehler) } else { c.resume() }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { fertig(nil) }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fertig(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { fertig(error) }
}

public enum VerifyFehler: Error, CustomStringConvertible {
    case zeitgrenze(String)
    case seite(String)
    case kompilierung(String)

    public var description: String {
        switch self { case let .zeitgrenze(s), let .seite(s), let .kompilierung(s): s }
    }
}
