# filtaro-filters

**Deutsch** · [English](#english)

Filterdaten für die App Filtaro (Werbeblocker für Safari). Eine Aktion in diesem Repository lädt jeden Tag öffentliche
Filterlisten, wandelt sie in Regeln für Safari um, prüft sie, signiert das Ergebnis und veröffentlicht es als Release.

- **Neuster Stand:** https://github.com/harbinde/filtaro-filters/releases/latest/download/manifest.json
- **Unterschrift:** `manifest.sig` neben dem Manifest, Ed25519 über genau die Bytes von `manifest.json`.
- **Öffentliche Schlüssel** (Base64, 32 Bytes):

  | Kennung | Schlüssel |
  |---|---|
  | aktuell (`2027a`) | `0wtZsJm8ievFbMLvOcn+H9sifxQ+RXUN00qKrWi9gPI=` |
  | Reserve (`2027b`) | `KEzBmYhEXKKpbvm33Oxat785ft8MuhcNOuUrbPvBcoQ=` |

- **Quellen und Lizenzen:** siehe [ATTRIBUTION.md](ATTRIBUTION.md). Die Listen wurden umgewandelt, zusammengeführt, von
  Doppelten befreit, und Regeln, die Safari nicht ausdrücken kann, sind weggelassen (`nicht-unterstuetzt.txt` im Release).
  Welche Fassung jeder Quelle eingeflossen ist, steht im Manifest und in `NOTICE.txt`.
- **Sprachlisten:** Von den meisten Sprachlisten sind nur die Regeln gegen Werbung übernommen. Was wegfällt, legt `auswahl` in
  `quellen.json` fest: Stücke unter einer Lizenz, die eine Weitergabe unter CC BY-SA nicht erlaubt, Abschnitte ohne Werbung, einzelne
  Regeln. Weggelassene Regeln stehen mit dem Vermerk `nicht-werbung` in `nicht-unterstuetzt.txt`. Lässt sich eine Sprachliste nicht
  erneuern, stehen ihre Regeln unverändert aus dem letzten Stand im neuen; `hinweise` im Manifest nennt Liste, Grund und Version.
- **Eigene Liste:** `eigene/aufraeumen.txt` entfernt leere Werbeflächen samt Kennzeichnung, wenn die Anzeige schon gesperrt ist.
  `eigene/popunder.txt` sperrt Skripte und Netze, die Werbung in neuen Tabs öffnen.
- **Schutz vor falschen Sperren:** Trifft eine Quelle die Startseite einer Website aus `eigene/schutzliste.txt`, bricht der Lauf ab.
  Über die Hosts in `eigene/links-offen.txt` laufen gewöhnliche Links, ihre Seiten werden nicht zusätzlich gesperrt.
- **Lizenz:** Die erzeugten Regeldateien stehen unter CC BY-SA 4.0 (Texte in [LICENSES/](LICENSES/)). Der Programmcode
  (`Sources/`) ist nicht zur Weitergabe freigegeben, siehe [LICENSE](LICENSE).

Bauen: `swift build -c release --product filtaro-filter` (macOS 26, Swift 6.2). `filtaro-filter hilfe` zeigt die Befehle.

## English

Filter data for the Filtaro app (an ad blocker for Safari). A workflow in this repository downloads public filter lists every
day, converts them to Safari content blocker rules, checks them, signs the result and publishes it as a release.

- **Latest set:** https://github.com/harbinde/filtaro-filters/releases/latest/download/manifest.json
- **Signature:** `manifest.sig` next to the manifest, Ed25519 over the exact bytes of `manifest.json`.
- **Public keys** (Base64, 32 bytes): see the table above.
- **Sources and licences:** see [ATTRIBUTION.md](ATTRIBUTION.md). The lists were converted, merged and de-duplicated, and
  rules that Safari cannot express were left out (`nicht-unterstuetzt.txt` in the release). The revision of each source is
  recorded in the manifest and in `NOTICE.txt`.
- **Language lists:** most language lists are reduced to their rules against advertising. `auswahl` in `quellen.json` defines what is
  left out: parts under a licence that does not allow redistribution under CC BY-SA, sections that are not about advertising, single
  rules. Rules left out this way are listed in `nicht-unterstuetzt.txt`, marked `nicht-werbung`. If a language list cannot be renewed, its
  rules are carried over unchanged from the previous set; `hinweise` in the manifest names the list, the reason and the version.
- **Own list:** `eigene/aufraeumen.txt` removes empty ad slots and their labels once the ad itself is blocked.
  `eigene/popunder.txt` blocks scripts and networks that open ads in new tabs.
- **Guards against false blocks:** the run stops if a source blocks the front page of a website in `eigene/schutzliste.txt`.
  Ordinary links run through the hosts in `eigene/links-offen.txt`, so their pages are not blocked additionally.
- **Licence:** the generated rule files are licensed under CC BY-SA 4.0 (texts in [LICENSES/](LICENSES/)). The program
  code (`Sources/`) is all rights reserved, see [LICENSE](LICENSE).

Build: `swift build -c release --product filtaro-filter` (macOS 26, Swift 6.2). `filtaro-filter hilfe` lists the commands.
