import FilterModel
import Foundation
import SafariRules

/// Liest einen Teil zurück, den `PartFile.data` geschrieben hat. Der letzte veröffentlichte Stand einer Sprachliste lässt sich so unverändert weiterverwenden.
///
/// Gelesen gilt nur, was beim Schreiben wieder **dieselben Bytes** ergibt. Jede Abweichung, auch ein Feld, das diese Fassung nicht kennt, wirft.
extension PartFile {
    public static func lese(_ daten: Data, quelle: SourceID, blocker: ContentBlockerExtension, nurAusnahmen: Bool) throws -> RulePart {
        let zeilen = daten.split(separator: UInt8(ascii: "\n"), omittingEmptySubsequences: false)
        guard let erste = zeilen.first else { throw ConverterError.internalInconsistency("Teil leer") }
        let dec = JSONDecoder()
        let kopf = try dec.decode(Kopf.self, from: Data(erste))
        guard kopf.format == 1, zeilen.count == kopf.gruppen.count + 2 else { throw ConverterError.internalInconsistency("Kopfzeile von \(kopf.teil)") }
        var g = RuleGroups()
        for (gruppe, zeile) in zip(kopf.gruppen, zeilen.dropFirst()) {
            guard let ziel = gruppen[gruppe.name] else { throw ConverterError.internalInconsistency("Gruppe \(gruppe.name) in \(kopf.teil)") }
            g[keyPath: ziel] = try dec.decode([GeleseneRegel].self, from: Data("[".utf8) + zeile + Data("]".utf8)).map(\.regel)
        }
        let teil = RulePart(id: PartID(rawValue: kopf.teil), source: quelle, blocker: blocker, isExceptionCopy: nurAusnahmen, groups: g, needsDocumentClosingRule: kopf.abschlussregel ?? false)
        guard try data(teil) == daten else { throw ConverterError.internalInconsistency("\(kopf.teil) ergibt beim Schreiben andere Bytes") }
        return teil
    }

    private struct Kopf: Decodable {
        struct Gruppe: Decodable { let name: String }
        let format: Int
        let teil: String
        let abschlussregel: Bool?
        let gruppen: [Gruppe]
    }

    nonisolated(unsafe) private static let gruppen: [String: WritableKeyPath<RuleGroups, [Rule]>] = [
        "genericHide": \.genericHide, "genericHideConditional": \.genericHideConditional, "genericHideExceptions": \.genericHideExceptions, "siteHide": \.siteHide,
        "allHideExceptions": \.allHideExceptions, "network": \.network, "documentBlocks": \.documentBlocks, "networkExceptions": \.networkExceptions,
        "importantBlocks": \.importantBlocks,
    ]
}

/// Eine Regel in der Form, in der Safari sie liest.
private struct GeleseneRegel: Decodable {
    let regel: Rule

    private enum Aussen: String, CodingKey { case trigger, action }
    private enum Ausloeser: String, CodingKey {
        case filter = "url-filter", filterKlein = "url-filter-is-case-sensitive", typen = "resource-type", partei = "load-type", rahmen = "load-context"
        case ifDomain = "if-domain", unlessDomain = "unless-domain", ifTop = "if-top-url", unlessTop = "unless-top-url", ifFrame = "if-frame-url", unlessFrame = "unless-frame-url"
        case seiteKlein = "top-url-filter-is-case-sensitive"
    }
    private enum Aktion: String, CodingKey { case type, selector }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Aussen.self)
        let t = try c.nestedContainer(keyedBy: Ausloeser.self, forKey: .trigger), a = try c.nestedContainer(keyedBy: Aktion.self, forKey: .action)
        func menge<T: RawRepresentable & Hashable>(_ k: Ausloeser, _: T.Type) throws -> Set<T> where T.RawValue == String {
            Set(try (t.decodeIfPresent([String].self, forKey: k) ?? []).map { wert in
                guard let w = T(rawValue: wert) else { throw DecodingError.dataCorruptedError(forKey: k, in: t, debugDescription: "unbekannt: \(wert)") }
                return w
            })
        }
        func texte(_ k: Ausloeser) throws -> [String]? { try t.decodeIfPresent([String].self, forKey: k) }
        var bedingung: Condition?
        if let d = try texte(.ifDomain) { bedingung = .ifDomain(try d.map { try Domain($0) }) }
        if let d = try texte(.unlessDomain) { bedingung = .unlessDomain(try d.map { try Domain($0) }) }
        if let u = try texte(.ifTop) { bedingung = .ifTopURL(u) }
        if let u = try texte(.unlessTop) { bedingung = .unlessTopURL(u) }
        if let u = try texte(.ifFrame) { bedingung = .ifFrameURL(u) }
        if let u = try texte(.unlessFrame) { bedingung = .unlessFrameURL(u) }
        let aktion: Action
        switch try a.decode(String.self, forKey: .type) {
        case "block": aktion = .block
        case "block-cookies": aktion = .blockCookies
        case "css-display-none": aktion = .cssDisplayNone(selector: try a.decode(String.self, forKey: .selector))
        case "ignore-previous-rules": aktion = .ignorePreviousRules
        case "make-https": aktion = .makeHTTPS
        case let andere: throw DecodingError.dataCorruptedError(forKey: .type, in: a, debugDescription: "unbekannt: \(andere)")
        }
        regel = try Rule(
            urlFilter: t.decode(String.self, forKey: .filter), urlFilterIsCaseSensitive: t.decodeIfPresent(Bool.self, forKey: .filterKlein) ?? false,
            resourceTypes: menge(.typen, ResourceType.self), loadTypes: menge(.partei, LoadType.self), loadContexts: menge(.rahmen, LoadContext.self),
            condition: bedingung, topURLFilterIsCaseSensitive: t.decodeIfPresent(Bool.self, forKey: .seiteKlein) ?? false, action: aktion)
    }
}
