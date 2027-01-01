import FilterConvert
import FilterModel
import Foundation
import SafariRules

/// Ein Satz Teile, der zusammen eine Regeldatei ergibt: so, wie die App ihn bei einer Einstellung der Nutzerin zusammensetzt.
public struct AssemblyUnit: Sendable, Hashable {
    /// Name der Datei, `ads` oder `ads-2` (zweiter Content Blocker derselben Extension).
    public let name: String
    public let blocker: ContentBlockerExtension
    public let netzwerkteil: Int
    /// `alles`, `nur <quelle>` oder `nichts`.
    public let label: String
    public let teile: [PartID]

    public var kennung: String { "\(name) (\(label))" }
    public var istAlles: Bool { label == "alles" }
}

/// Wie viel ein Teil zu einer Datei beiträgt. Für die Meldung, wenn das Budget nicht reicht.
public struct Beitrag: Sendable, Equatable {
    public let teil: PartID
    public let regeln: Int
    public let bytes: Int
}

public struct BudgetZeile: Sendable, Equatable {
    public let name: String
    public let regeln: Int
    public let alleMitBedingung: Int
    public let bytes: Int
    public let grenzeRegeln: Int
    public let grenzeAlleMitBedingung: Int
    public let grenzeBytes: Int?

    /// Welche der drei Werte überschritten sind.
    public var verletzt: [String] {
        var v: [String] = []
        if regeln > grenzeRegeln { v.append("Regeln \(regeln) > \(grenzeRegeln)") }
        if alleMitBedingung > grenzeAlleMitBedingung { v.append("`.*` mit Bedingung \(alleMitBedingung) > \(grenzeAlleMitBedingung)") }
        if let g = grenzeBytes, bytes > g { v.append("Bytes \(bytes) > \(g)") }
        return v
    }

    public var ok: Bool { verletzt.isEmpty }
}

public enum VerifyBudgetFehler: Error, CustomStringConvertible {
    case ueberschritten(BudgetZeile, beitraege: [Beitrag])

    public var description: String {
        switch self {
        case let .ueberschritten(z, beitraege):
            let je = beitraege.sorted { $0.regeln > $1.regeln }.prefix(8).map { "\($0.teil.rawValue): \($0.regeln) Regeln, \($0.bytes) Bytes" }.joined(separator: "; ")
            return "Budget von \(z.name) überschritten (\(z.verletzt.joined(separator: ", "))). Beiträge: \(je)"
        }
    }
}

/// Setzt Teile je Extension zusammen: jede Extension mit allem eingeschaltet, dazu jede
/// Quelle einzeln und «nichts aktiv». Gebaut wird mit demselben `RuleBuilder` wie in der App, nur ohne Budgetgrenze;
/// das Budget prüft `budget(_:)` und meldet, statt zu kürzen.
public enum Zusammensetzer {
    /// Name der Datei und Nummer des Netzwerkteils aus der Kennung eines Teils (`quelle@ads`, `quelle@ads-2`).
    public static func ziel(von id: PartID) -> (blocker: ContentBlockerExtension, teil: Int)? {
        guard let at = id.rawValue.lastIndex(of: "@") else { return nil }
        let rest = id.rawValue[id.rawValue.index(after: at)...]
        let stuecke = rest.split(separator: "-", maxSplits: 1)
        guard let name = stuecke.first, let blocker = ContentBlockerExtension(rawValue: String(name)) else { return nil }
        return (blocker, stuecke.count == 2 ? Int(stuecke[1]) ?? 1 : 1)
    }

    /// Alle Einheiten: je (Extension, Netzwerkteil) `alles`, `nur <quelle>` (ohne Wiederholung von `alles`) und `nichts`.
    public static func einheiten(_ teile: [RulePart]) -> [AssemblyUnit] {
        var nachZiel: [String: [RulePart]] = [:]
        var infos: [String: (ContentBlockerExtension, Int)] = [:]
        for t in teile {
            guard let (b, n) = ziel(von: t.id) else { continue }
            let name = n == 1 ? b.id : "\(b.id)-\(n)"
            nachZiel[name, default: []].append(t)
            infos[name] = (b, n)
        }
        var out: [AssemblyUnit] = []
        for name in nachZiel.keys.sorted() {
            let (b, n) = infos[name]!
            let alle = nachZiel[name]!.sorted { $0.id < $1.id }
            out.append(AssemblyUnit(name: name, blocker: b, netzwerkteil: n, label: "alles", teile: alle.map(\.id)))
            for quelle in Set(alle.map(\.source)).sorted() {
                let ids = alle.filter { $0.source == quelle }.map(\.id)
                if ids.count == alle.count { continue }
                out.append(AssemblyUnit(name: name, blocker: b, netzwerkteil: n, label: "nur \(quelle.rawValue)", teile: ids))
            }
            out.append(AssemblyUnit(name: name, blocker: b, netzwerkteil: n, label: "nichts", teile: []))
        }
        return out
    }

    /// Baut die Datei. Die Abschlussregel kommt, wenn ein Teil sie verlangt.
    public static func baue(_ einheit: AssemblyUnit, aus teile: [RulePart]) throws -> BuiltRuleFile {
        let ids = Set(einheit.teile)
        var g = RuleGroups()
        for t in teile where ids.contains(t.id) {
            g.genericHide += t.groups.genericHide
            g.genericHideConditional += t.groups.genericHideConditional
            g.genericHideExceptions += t.groups.genericHideExceptions
            g.siteHide += t.groups.siteHide
            g.allHideExceptions += t.groups.allHideExceptions
            g.network += t.groups.network
            g.documentBlocks += t.groups.documentBlocks
            g.networkExceptions += t.groups.networkExceptions
            g.importantBlocks += t.groups.importantBlocks
            if t.needsDocumentClosingRule { g.documentClosingRule = true }
        }
        return try RuleBuilder(blocker: einheit.blocker, budget: .unbegrenzt).build(g)
    }

    /// Die drei Werte gegen die Grenzen. `maxBytes` kann offen sein (`nil`).
    public static func budget(_ einheit: AssemblyUnit, _ datei: BuiltRuleFile, grenze: RuleBudget = .standard) -> BudgetZeile {
        BudgetZeile(
            name: einheit.name, regeln: datei.ruleCount, alleMitBedingung: datei.matchAllConditionalRuleCount, bytes: datei.byteCount,
            grenzeRegeln: grenze.totalRules, grenzeAlleMitBedingung: grenze.maxMatchAllConditionalRules, grenzeBytes: grenze.maxBytes)
    }

    public static func beitraege(_ einheit: AssemblyUnit, aus teile: [RulePart]) throws -> [Beitrag] {
        let ids = Set(einheit.teile)
        return try teile.filter { ids.contains($0.id) }.map { t in
            Beitrag(teil: t.id, regeln: t.regelZahl, bytes: try PartFile.data(t).count)
        }
    }
}

extension RulePart {
    /// Regeln aller Gruppen, so wie `regeln` im Manifest sie zählt.
    public var regelZahl: Int {
        let g = groups
        return g.genericHide.count + g.genericHideConditional.count + g.genericHideExceptions.count + g.siteHide.count
            + g.allHideExceptions.count + g.network.count + g.documentBlocks.count + g.networkExceptions.count + g.importantBlocks.count
    }
}

extension RuleBudget {
    /// Grösser als jede echte Datei: Hier wird gemessen, die Grenze prüft `Zusammensetzer.budget`.
    static let unbegrenzt = RuleBudget(totalRules: .max, maxMatchAllConditionalRules: .max, maxBytes: nil)
}
