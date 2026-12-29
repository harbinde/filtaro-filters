import FilterModel
import Foundation
import SafariRules

/// Eine Gruppe von Dateien einer Quelle: ein Ordner im Repo und die Namen der freigegebenen Dateien darin.
/// Nie ganze Ordner laden: Die Liste der Dateien ist die Freigabe.
public struct SourceGroup: Codable, Sendable, Hashable {
    /// Ordner im Repo, leer für die Wurzel.
    public let ordner: String
    /// Ordner im lokalen Spiegel (nur für `--lokal` und Tests), sonst die Kennung der Quelle.
    public let spiegel: String?
    public let dateien: [String]

    public init(ordner: String, spiegel: String? = nil, dateien: [String]) {
        self.ordner = ordner
        self.spiegel = spiegel
        self.dateien = dateien
    }

    /// Pfad einer Datei im Repo.
    public func pfad(_ datei: String) -> String { ordner.isEmpty ? datei : ordner + "/" + datei }
}

/// Ein Abschnitt einer Datei, die eine andere Quelle liefert. Er beginnt mit der Kommentarzeile `beginn` und endet vor der Zeile `ende`
/// (oder am Ende der Datei). Zeilen mit dieser Nummer bleiben, was sie in der Datei sind: Die übrigen Zeilen werden leer, damit Meldungen
/// auf die richtige Zeile zeigen.
public struct Abschnitt: Codable, Sendable, Hashable {
    /// Dateiname in der Quelle, aus der abgeleitet wird (ohne Ordner).
    public let datei: String
    /// Kommentarzeile, mit der der Abschnitt beginnt. Gross und Klein gelten gleich, Leerraum am Rand nicht.
    public let beginn: String
    /// Zeile, vor der der Abschnitt endet. `nil`: am Ende der Datei.
    public let ende: String?
    /// Zeilen mit Inhalt (ohne Kommentare), die der Abschnitt haben darf. Ausserhalb wird er nicht übernommen und der Lauf warnt: Hat die
    /// Liste ihre Gliederung umgebaut, soll nicht plötzlich ein Vielfaches oder nichts mehr in der Ableitung stehen.
    public let mindestens: Int
    public let hoechstens: Int

    public init(datei: String, beginn: String, ende: String? = nil, mindestens: Int, hoechstens: Int) {
        self.datei = datei
        self.beginn = beginn
        self.ende = ende
        self.mindestens = mindestens
        self.hoechstens = hoechstens
    }
}

/// Eine Quelle, die aus Abschnitten einer anderen entsteht (zum Beispiel «App-Banner» aus den Benachrichtigungen). Sie bekommt eigene
/// Teile und damit einen eigenen Schalter. Die Zeilen bleiben in der Quelle, aus der sie stammen, solange `abziehen` aus ist: Wer eine
/// ältere Fassung der App hat, kennt den Schalter nicht und darf nichts verlieren.
public struct Ableitung: Codable, Sendable, Hashable {
    /// Kennung der Quelle, aus der abgeleitet wird.
    public let von: String
    public let abschnitte: [Abschnitt]
    /// `true`: Die Zeilen der Abschnitte verschwinden aus der Quelle `von`. Erst einschalten, wenn eine App-Fassung mit dem Schalter
    /// ausgeliefert ist.
    public let abziehen: Bool

    public init(von: String, abschnitte: [Abschnitt], abziehen: Bool = false) {
        self.von = von
        self.abschnitte = abschnitte
        self.abziehen = abziehen
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        von = try c.decode(String.self, forKey: .von)
        abschnitte = try c.decode([Abschnitt].self, forKey: .abschnitte)
        abziehen = try c.decodeIfPresent(Bool.self, forKey: .abziehen) ?? false
    }
}

/// Eintrag in `quellen.json`: eine Liste samt Lizenz, Autoren, Kategorie und Extension.
public struct SourceEntry: Codable, Sendable, Hashable {
    public let id: String
    public let name: String
    /// Kategorie, die die App schaltet (`ads`, `privacy`, `cookies`, `annoyances`, `newsletter`, `social`, `malware`, `cryptoMining`, `adult`).
    public let kategorie: String
    /// Extension, in der die Sperren der Quelle liegen (Heimat).
    public let `extension`: ContentBlockerExtension
    public let sprache: String?
    public let format: SourceFormat
    public let lizenz: String
    public let lizenzUrl: String
    public let autoren: String
    public let homepage: String
    /// `owner/name` auf GitHub.
    public let repo: String
    public let zweig: String
    public let gruppen: [SourceGroup]
    /// Weniger Zeilen mit Inhalt (ohne Kommentare) gelten als unplausibel.
    public let mindestZeilen: Int
    /// Zeilen, die im Kopf der ersten Datei stehen müssen (Lizenzzeile). Fehlt eine, hat sich die Lizenz geändert:
    /// nicht veröffentlichen, melden.
    public let kopfPflicht: [String]
    public let aktiv: Bool
    /// Quelle ohne GitHub-Repo: Grundadresse (https, mit Schrägstrich am Ende), an die der Dateiname jeder Datei gehängt wird. `repo` und
    /// `zweig` sind dann nur Namen. Als Stand gilt der Inhalt selbst: Die Kennung des Standes ist seine Prüfsumme.
    public let adresse: String?
    /// Nur die Seite sperren: Aus jeder Sperre wird eine Sperre des Hauptdokuments, Unterressourcen bleiben frei. So wird aus einer
    /// Liste voller Domains wenige Regeln.
    public let nurSeite: Bool
    /// Eigene Liste: Die Dateien liegen im selben Repo wie `quellen.json`, die Pfade gelten ab ihrem Ordner. Nichts wird geladen und
    /// nichts zwischengespeichert, `repo` und `zweig` sind nur Namen. Kennung des Standes ist die Prüfsumme des Inhalts, sein
    /// Datum die Kopfzeile `! Stand: JJJJ-MM-TT`.
    public let eigen: Bool
    /// Die Quelle besteht (auch) aus Abschnitten einer anderen Quelle. Zusammen mit `eigen` kommt eine eigene Liste dazu.
    public let ableitung: Ableitung?

    public init(
        id: String, name: String, kategorie: String, extension: ContentBlockerExtension, sprache: String?, format: SourceFormat, lizenz: String,
        lizenzUrl: String, autoren: String, homepage: String, repo: String, zweig: String, gruppen: [SourceGroup], mindestZeilen: Int,
        kopfPflicht: [String], aktiv: Bool, adresse: String? = nil, nurSeite: Bool = false, eigen: Bool = false,
        ableitung: Ableitung? = nil
    ) {
        self.id = id; self.name = name; self.kategorie = kategorie; self.extension = `extension`; self.sprache = sprache; self.format = format
        self.lizenz = lizenz; self.lizenzUrl = lizenzUrl; self.autoren = autoren; self.homepage = homepage; self.repo = repo; self.zweig = zweig
        self.gruppen = gruppen; self.mindestZeilen = mindestZeilen; self.kopfPflicht = kopfPflicht; self.aktiv = aktiv
        self.adresse = adresse; self.nurSeite = nurSeite; self.eigen = eigen; self.ableitung = ableitung
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); name = try c.decode(String.self, forKey: .name)
        kategorie = try c.decode(String.self, forKey: .kategorie); `extension` = try c.decode(ContentBlockerExtension.self, forKey: .extension)
        sprache = try c.decodeIfPresent(String.self, forKey: .sprache); format = try c.decode(SourceFormat.self, forKey: .format)
        lizenz = try c.decode(String.self, forKey: .lizenz); lizenzUrl = try c.decode(String.self, forKey: .lizenzUrl)
        autoren = try c.decode(String.self, forKey: .autoren); homepage = try c.decode(String.self, forKey: .homepage)
        repo = try c.decode(String.self, forKey: .repo); zweig = try c.decode(String.self, forKey: .zweig)
        gruppen = try c.decode([SourceGroup].self, forKey: .gruppen); mindestZeilen = try c.decode(Int.self, forKey: .mindestZeilen)
        kopfPflicht = try c.decode([String].self, forKey: .kopfPflicht); aktiv = try c.decode(Bool.self, forKey: .aktiv)
        adresse = try c.decodeIfPresent(String.self, forKey: .adresse); nurSeite = try c.decodeIfPresent(Bool.self, forKey: .nurSeite) ?? false
        eigen = try c.decodeIfPresent(Bool.self, forKey: .eigen) ?? false
        ableitung = try c.decodeIfPresent(Ableitung.self, forKey: .ableitung)
    }

    public var sourceID: SourceID { SourceID(id) }
    public var dateiAnzahl: Int { gruppen.reduce(0) { $0 + $1.dateien.count } }
}

public struct SourceRegistry: Codable, Sendable {
    public let format: Int
    public let geprueft: String
    public let hinweis: String?
    /// Eigene Dateien neben `quellen.json`, je Zeile ein Host mit Grund (`HostListe`): über welche Hosts gewöhnliche Links laufen und
    /// welche Websites keine Quelle als ganze Seite sperren darf.
    public let linksOffen: String?
    public let schutzliste: String?
    public let quellen: [SourceEntry]

    public init(format: Int, geprueft: String, hinweis: String? = nil, linksOffen: String? = nil, schutzliste: String? = nil, quellen: [SourceEntry]) {
        self.format = format
        self.geprueft = geprueft
        self.hinweis = hinweis
        self.linksOffen = linksOffen
        self.schutzliste = schutzliste
        self.quellen = quellen
    }

    public static func lade(von url: URL) throws -> SourceRegistry {
        let reg = try JSONDecoder().decode(SourceRegistry.self, from: Data(contentsOf: url))
        try reg.pruefe()
        return reg
    }

    /// Doppelte Kennungen, Kennungen mit `@`, Quellen ohne Dateien und Ordner statt Dateien sind Fehler.
    public func pruefe() throws {
        guard format == 1 else { throw QuellenFehler.ungueltig("Format \(format) unbekannt") }
        // Nur unterhalb von quellen.json, nie irgendwo auf der Platte.
        for p in [linksOffen, schutzliste].compactMap(\.self) where p.isEmpty || p.hasPrefix("/") || p.split(separator: "/").contains("..") {
            throw QuellenFehler.ungueltig("Pfad \(p) liegt ausserhalb")
        }
        var gesehen: Set<String> = []
        for q in quellen {
            guard !q.id.isEmpty, q.id == q.id.lowercased(), !q.id.contains("@"), !q.id.contains(" ") else {
                throw QuellenFehler.ungueltig("Kennung \(q.id)")
            }
            guard gesehen.insert(q.id).inserted else { throw QuellenFehler.ungueltig("Kennung \(q.id) doppelt") }
            if let a = q.adresse, !(a.hasPrefix("https://") && a.hasSuffix("/")) {
                throw QuellenFehler.ungueltig("\(q.id): adresse muss mit https:// beginnen und mit / enden")
            }
            if q.eigen {
                guard q.adresse == nil else { throw QuellenFehler.ungueltig("\(q.id): eigene Liste mit adresse") }
                // Nur unterhalb von quellen.json, nie irgendwo auf der Platte.
                for g in q.gruppen where g.ordner.hasPrefix("/") || g.ordner.split(separator: "/").contains("..") {
                    throw QuellenFehler.ungueltig("\(q.id): Ordner \(g.ordner) liegt ausserhalb")
                }
            }
            if let a = q.ableitung {
                guard let eltern = quellen.first(where: { $0.id == a.von }) else { throw QuellenFehler.ungueltig("\(q.id): Quelle \(a.von) fehlt") }
                guard eltern.ableitung == nil, eltern.id != q.id else { throw QuellenFehler.ungueltig("\(q.id): \(a.von) ist selbst abgeleitet") }
                guard q.eigen, q.adresse == nil else { throw QuellenFehler.ungueltig("\(q.id): eine Ableitung braucht eine eigene Liste, keine Adresse") }
                guard !a.abschnitte.isEmpty else { throw QuellenFehler.ungueltig("\(q.id): keine Abschnitte") }
                let dateien = Set(eltern.gruppen.flatMap(\.dateien))
                for x in a.abschnitte {
                    guard dateien.contains(x.datei) else { throw QuellenFehler.ungueltig("\(q.id): \(x.datei) gehört nicht zu \(a.von)") }
                    guard !x.beginn.trimmingCharacters(in: .whitespaces).isEmpty, x.mindestens >= 0, x.hoechstens >= x.mindestens else {
                        throw QuellenFehler.ungueltig("\(q.id): Abschnitt \(x.datei) unlesbar")
                    }
                }
            }
            guard q.dateiAnzahl > 0 else { throw QuellenFehler.ungueltig("\(q.id): keine Dateien") }
            for d in q.gruppen.flatMap(\.dateien) where d.isEmpty || d.contains("/") || d.hasPrefix(".") {
                throw QuellenFehler.ungueltig("\(q.id): \(d) ist keine einzelne Datei")
            }
            if q.repo == "easylist/listefr", q.gruppen.flatMap(\.dateien).contains("hosts.txt") {
                throw QuellenFehler.ungueltig("hosts.txt der Liste FR ist nicht kommerziell nutzbar")
            }
        }
    }

    public var aktive: [SourceEntry] { quellen.filter(\.aktiv) }
}

public enum QuellenFehler: Error, CustomStringConvertible {
    case ungueltig(String)
    case hostliste(zeile: Int, String)
    public var description: String {
        switch self {
        case let .ungueltig(s): "quellen.json: \(s)"
        case let .hostliste(zeile, s): "Hostliste, Zeile \(zeile): \(s)"
        }
    }
}
