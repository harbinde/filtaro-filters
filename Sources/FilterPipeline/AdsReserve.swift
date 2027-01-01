import FilterConvert
import FilterModel
import FilterPublish
import FilterSource
import FilterSyntax
import FilterVerify
import Foundation
import SafariRules

/// Reserve für den Tag, an dem «Ads» mit allen Listen mehr Regeln hat, als die App annimmt. Ohne sie bricht der Lauf dann ab, und niemand bekommt neue Listen.
///
/// Weg fällt, in dieser Reihenfolge und nur so viel, wie nötig ist:
/// 1. Regeln, die nur ein neues Fenster verhindern und deren Seite ohnehin gesperrt ist. Das Fenster geht dann auf und bleibt leer.
/// 2. Die jüngsten Hosts aus `datei`, der Liste mit fast dem ganzen Zuwachs. Sie ist alphabetisch, ein Alter steht nirgends: Jung heisst, noch nicht im
///    letzten veröffentlichten Stand. Was einmal ausgeliefert ist, fällt so nie wieder weg, und räumt die Liste auf, kommen die neuen Hosts von selbst nach.
///
/// Reicht beides nicht, bleibt es beim Abbruch.
public struct AdsReserve: Sendable {
    public var quelle: String
    public var datei: String
    /// So viele Regeln bleiben unter der Grenze frei: Die App hängt an «Ads» noch eigene an, etwa für Websites mit Pause.
    public var luft: Int

    public init(quelle: String = "easylist", datei: String = "easylist_adservers.txt", luft: Int = 100) {
        self.quelle = quelle
        self.datei = datei
        self.luft = luft
    }

    /// Was die Reserve wegliess.
    public struct Kuerzung: Sendable {
        public let quelle: String
        public let datei: String
        public let regelnVorher: Int
        public let grenze: Int
        public internal(set) var regelnNachher: Int
        public internal(set) var fenster = 0
        public internal(set) var zeilen: [SourceLine] = []

        public var hinweis: Manifest.Hinweis {
            Manifest.Hinweis(quelle: quelle, sprache: nil, art: "reserve", text: "Ads hätte \(regelnVorher) Regeln, Platz ist für \(grenze); weggelassen: \(fenster) Regeln nur gegen neue Fenster, \(zeilen.count) neue Hosts aus \(datei)")
        }
    }

    /// `||host^` aus der Datei, mit ihrer Zeile.
    struct Host: Sendable {
        let name: String
        let zeile: SourceLine
    }

    static func hosts(_ zeilen: [ParsedLine]) -> [Host] {
        zeilen.compactMap { z in
            guard case let .network(f, l) = z, !f.isException, !f.badfilter, case let .host(name, pfad) = f.pattern, pfad == "^" || pfad.isEmpty else { return nil }
            return Host(name: name, zeile: l)
        }
    }

    static func istAds(_ t: RulePart) -> Bool { Schreibweise.dateiname(t.id) == "ads" }
    static func regeln(_ teile: [RulePart]) -> Int {
        let ads = teile.filter(istAds)
        return ads.reduce(0) { $0 + $1.regelZahl } + (ads.contains(where: \.needsDocumentClosingRule) ? 1 : 0)
    }

    /// `fest`: Teile aus dem letzten Stand, sie bleiben unberührt. `frueher`: die Hosts, die im letzten Stand schon gesperrt waren, `nil` ohne Stand. Wird erst
    /// gerufen, wenn die erste Stufe nicht reicht.
    func kuerze(_ teile: [RulePart], grenze: Int, fest: Set<PartID>, hosts: [Host], frueher: () async throws -> Set<String>?) async throws -> (teile: [RulePart], kuerzung: Kuerzung?) {
        let vorher = Self.regeln(teile)
        guard vorher > grenze else { return (teile, nil) }
        var teile = teile, k = Kuerzung(quelle: quelle, datei: datei, regelnVorher: vorher, grenze: grenze, regelnNachher: vorher)

        for i in teile.indices where Self.istAds(teile[i]) && !fest.contains(teile[i].id) {
            var g = teile[i].groups
            let seiten = Set(g.documentBlocks.flatMap { r -> [String] in
                guard r.resourceTypes == [.topDocument], r.matchesEverything, r.loadTypes.isEmpty, case .ifDomain(let d)? = r.condition else { return [] }
                return d.filter(\.includeSubdomains).map(\.host)
            })
            guard !seiten.isEmpty else { continue }
            g.documentBlocks = g.documentBlocks.filter { r in
                guard k.regelnNachher > grenze, r.resourceTypes == [.popup], r.loadTypes.isEmpty, r.loadContexts.isEmpty, r.condition == nil, let host = r.ganzerHost,
                      Self.mitEltern(host).contains(where: seiten.contains) else { return true }
                k.fenster += 1
                k.regelnNachher -= 1
                return false
            }
            teile[i] = teile[i].mit(g)
        }

        if k.regelnNachher > grenze, let i = teile.firstIndex(where: { $0.source.rawValue == quelle && Self.istAds($0) && !fest.contains($0.id) }), let frueher = try await frueher() {
            var g = teile[i].groups
            var je: [String: Int] = [:]
            func jung(_ r: Rule) -> String? { r.condition == nil ? r.ganzerHost : nil }
            for r in g.network + g.documentBlocks { if let h = jung(r) { je[h, default: 0] += 1 } }
            var weg: Set<String> = []
            for h in hosts.reversed() where k.regelnNachher > grenze && !frueher.contains(h.name) && !weg.contains(h.name) {
                guard let n = je[h.name] else { continue }
                weg.insert(h.name)
                k.zeilen.append(h.zeile)
                k.regelnNachher -= n
            }
            g.network.removeAll { jung($0).map(weg.contains) ?? false }
            g.documentBlocks.removeAll { jung($0).map(weg.contains) ?? false }
            teile[i] = teile[i].mit(g)
        }
        return (teile, k)
    }

    private static func mitEltern(_ host: String) -> [String] {
        let stuecke = host.split(separator: ".")
        return stuecke.indices.map { stuecke[$0...].joined(separator: ".") }
    }
}

extension RulePart {
    fileprivate func mit(_ g: RuleGroups) -> RulePart {
        RulePart(id: id, source: source, blocker: blocker, isExceptionCopy: isExceptionCopy, groups: g, needsDocumentClosingRule: needsDocumentClosingRule)
    }
}
