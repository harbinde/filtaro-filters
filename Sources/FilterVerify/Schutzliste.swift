import FilterConvert
import FilterModel
import SafariRules

/// Eine grosse Website, deren Startseite eine Regel sperren würde.
public struct SchutzVerstoss: Equatable, Sendable {
    public let host: String
    public let quelle: SourceID
    public let teil: PartID
    public let regel: String
    public var text: String { "\(host) durch \(quelle.rawValue) (\(teil.rawValue), Regel \(regel.prefix(200)))" }
}

/// Prüft, dass keine Quelle eine der geschützten Websites als ganze Seite sperrt. Ein einziger falscher Eintrag in einer Liste gegen
/// Betrugsseiten würde sonst für alle Nutzer etwa die Suchmaschine sperren. Geprüft wird die Startseite mit und ohne `www`. Eine
/// Ausnahme, die den Eintrag wieder aufhebt, zählt nicht: Sie steht vielleicht in einem Teil, den die Nutzerin nicht eingeschaltet hat.
/// Subdomains (`ads.gross.example`) und einzelne Pfade darf eine Liste weiter sperren.
public enum Schutzliste {
    public static func verstoesse(_ teile: [RulePart], hosts: Set<String>) -> [SchutzVerstoss] {
        let namen = hosts.sorted().map { h in (host: h, alle: h.hasPrefix("www.") ? [h] : [h, "www." + h]) }
        var out: [SchutzVerstoss] = []
        for teil in teile {
            let g = teil.groups
            // Sperren ohne Typ treffen auch Seiten, ausser die Abschlussregel hebt sie wieder auf.
            let regeln = (teil.needsDocumentClosingRule ? [] : g.network) + g.documentBlocks + g.importantBlocks
            for regel in regeln where sperrtSeiten(regel) {
                for n in namen where n.alle.contains(where: { trifft(regel, $0) }) {
                    out.append(SchutzVerstoss(host: n.host, quelle: teil.source, teil: teil.id, regel: regel.urlFilter))
                }
            }
        }
        return out
    }

    private static func sperrtSeiten(_ r: Rule) -> Bool {
        guard case .block = r.action else { return false }
        // Eine Seite ist sich selbst gegenüber nie eine fremde Partei.
        if r.loadTypes == [.thirdParty] || r.loadContexts == [.childFrame] { return false }
        return r.resourceTypes.isEmpty || !r.resourceTypes.isDisjoint(with: [.topDocument, .document])
    }

    private static func trifft(_ r: Rule, _ host: String) -> Bool {
        let adressen = ["https://\(host)/", "http://\(host)/"]
        guard URLFilterMatch.matches(r.urlFilter, any: adressen) else { return false }
        func in_(_ d: [Domain]) -> Bool { d.contains { $0.host == host || ($0.includeSubdomains && host.hasSuffix("." + $0.host)) } }
        return switch r.condition {
        case nil: true
        case let .ifDomain(d): in_(d)
        case let .unlessDomain(d): !in_(d)
        case let .ifTopURL(u), let .ifFrameURL(u): u.contains { URLFilterMatch.matches($0, any: adressen) }
        case let .unlessTopURL(u), let .unlessFrameURL(u): !u.contains { URLFilterMatch.matches($0, any: adressen) }
        }
    }
}
