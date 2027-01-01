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
              Changes:  \(q.gekuerzt == true ? "reduced to rules against advertising, then converted" : "converted")


            """
        }
        let mit = m.quellen.filter { $0.lizenz == "MIT" }.sorted { $0.id < $1.id }
        if !mit.isEmpty {
            s += "Licence text (MIT) for \(mit.map(\.name).joined(separator: ", "))\n\n"
            // Die Lizenz verlangt den Urheberrechtsvermerk samt Text in jeder Kopie. In `autoren` steht er wörtlich vorn, dahinter die Adresse.
            for q in mit { s += "\(vermerk(q.autoren))  [\(q.name)]\n" }
            s += "\n" + mitText + "\n"
        }
        return s
    }

    /// `Copyright (c) 2017 Hosh (https://…)` ohne die Adresse.
    static func vermerk(_ autoren: String) -> String {
        guard let r = autoren.range(of: " (http") else { return autoren }
        return String(autoren[..<r.lowerBound])
    }

    public static let mitText = """
        Permission is hereby granted, free of charge, to any person obtaining a copy
        of this software and associated documentation files (the "Software"), to deal
        in the Software without restriction, including without limitation the rights
        to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
        copies of the Software, and to permit persons to whom the Software is
        furnished to do so, subject to the following conditions:

        The above copyright notice and this permission notice shall be included in all
        copies or substantial portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
        IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
        FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
        AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
        LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
        OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
        SOFTWARE.
        """
}
