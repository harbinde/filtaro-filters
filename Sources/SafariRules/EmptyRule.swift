import Foundation

/// Die Leerregel `[]` ist für WebKit ein Fehler.
/// Sie trifft nie etwas, weil `leer.invalid` keine echte Domain ist.
public enum EmptyRule {
    public static let json = #"[{"trigger":{"url-filter":"^https?://leer\\.invalid/"},"action":{"type":"block"}}]"#

    public static var data: Data { Data(json.utf8) }
}
