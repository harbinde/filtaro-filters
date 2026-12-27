import FilterModel
import Foundation
import SafariRules

/// Schreibt einen Teil als Datei: erste Zeile der Kopf, danach je Gruppe eine Zeile mit fertigen,
/// durch Komma getrennten Safari-Regeln. Die App reiht die Zeilen gleicher Gruppen aneinander, ohne eine Regel zu lesen.
public enum PartFile {
    /// Gruppen in der Reihenfolge, in der `RuleBuilder` sie zusammensetzt.
    public static let groupNames = [
        "genericHide", "genericHideConditional", "genericHideExceptions", "siteHide", "allHideExceptions", "network", "documentBlocks",
        "networkExceptions", "importantBlocks",
    ]

    public static func data(_ part: RulePart) throws -> Data {
        let g = part.groups
        // Dieselbe Prüfung und Schreibweise wie im Builder der App: jede Gruppe einzeln gebaut, ohne die eckigen Klammern.
        let builder = RuleBuilder(blocker: part.blocker, budget: RuleBudget(totalRules: .max, maxMatchAllConditionalRules: .max, maxBytes: nil))
        let groups: [(Int, RuleGroups)] = [
            (g.genericHide.count, RuleGroups(genericHide: g.genericHide)),
            (g.genericHideConditional.count, RuleGroups(genericHideConditional: g.genericHideConditional)),
            (g.genericHideExceptions.count, RuleGroups(genericHideExceptions: g.genericHideExceptions)),
            (g.siteHide.count, RuleGroups(siteHide: g.siteHide)),
            (g.allHideExceptions.count, RuleGroups(allHideExceptions: g.allHideExceptions)),
            (g.network.count, RuleGroups(network: g.network)),
            (g.documentBlocks.count, RuleGroups(documentBlocks: g.documentBlocks)),
            (g.networkExceptions.count, RuleGroups(networkExceptions: g.networkExceptions)),
            (g.importantBlocks.count, RuleGroups(importantBlocks: g.importantBlocks)),
        ]
        var header: [String] = []
        var body = Data()
        for (name, (count, group)) in zip(groupNames, groups) where count > 0 {
            let line = try builder.build(group).data.dropFirst().dropLast()
            header.append(#"{"name":"\#(name)","regeln":\#(count),"bytes":\#(line.count)}"#)
            body.append(line)
            body.append(UInt8(ascii: "\n"))
        }
        let closing = part.needsDocumentClosingRule ? #","abschlussregel":true"# : ""
        var out = Data(#"{"format":1,"teil":"\#(part.id.rawValue)"\#(closing),"gruppen":[\#(header.joined(separator: ","))]}"#.utf8)
        out.append(UInt8(ascii: "\n"))
        out.append(body)
        return out
    }
}
