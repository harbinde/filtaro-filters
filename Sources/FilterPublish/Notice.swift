import Foundation

/// `NOTICE.txt` neben dem Manifest: Die Regeldateien sind JSON und können keinen Kommentar tragen. Hier steht darum, woraus sie
/// entstanden sind, unter welcher Lizenz, in welchem Stand der Quelle und wie sie verändert wurden.
public enum Notice {
    public static let ausgabeLizenz = "Creative Commons Attribution-ShareAlike 4.0 International (CC BY-SA 4.0), https://creativecommons.org/licenses/by-sa/4.0/"

    public static func text(_ m: Manifest) -> String {
        var s = """
        Filter data, set \(m.version), built \(m.erzeugt)

        The rule files of this set (the files ending in .ftr.z, described by manifest.json) are Safari content blocker rules
        generated from the filter lists below. The lists were converted to Safari's JSON rule format, merged, de-duplicated and
        reduced: rules that Safari cannot express were left out (see nicht-unterstuetzt.txt). Every rule file carries only the
        rules of one source.

        Unless noted otherwise, the generated rule files are licensed under
        \(ausgabeLizenz)
        You may use, change and share them, including commercially, under its terms.
        The list authors are not affiliated with this project and do not endorse it.
        The rules are provided as is, without warranty of any kind.

        Sources


        """
        for q in m.quellen.sorted(by: { $0.id < $1.id }) {
            s += """
            \(q.name)
              Authors:  \(q.autoren)
              Licence:  \(q.lizenz) (\(q.lizenzUrl))
              Revision: \(q.commit)
              Dated:    \(q.stand)
              Changes:  converted


            """
        }
        return s
    }
}
