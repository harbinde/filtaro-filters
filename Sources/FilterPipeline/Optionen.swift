import FilterConvert
import FilterModel
import FilterPublish
import FilterSource
import FilterVerify
import Foundation
import SafariRules

/// Die Stufen der Kette, in der Reihenfolge, in der sie aufeinander aufbauen.
public enum Stufe: Int, Comparable, Sendable, CaseIterable {
    case laden, umwandeln, pruefen, ausgeben
    public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }

    public var name: String {
        switch self {
        case .laden: "laden"
        case .umwandeln: "umwandeln"
        case .pruefen: "pruefen"
        case .ausgeben: "ausgeben"
        }
    }
}

/// Alles, was ein Lauf braucht. Nichts davon ist global: Die Tests bauen sich eigene Optionen gegen einen lokalen Server.
public struct PipelineOptionen: Sendable {
    public var registry: SourceRegistry
    public var herkunft: Herkunft
    /// Ordner von `quellen.json`: Hier liegen die eigenen Listen.
    public var eigenerOrdner: URL?
    /// Zwischenspeicher der geladenen Listen.
    public var cacheOrdner: URL
    /// Hilfsdateien (Kompilieren).
    public var arbeitsOrdner: URL
    public var ausgabeOrdner: URL
    /// Letzte Ausgabe zum Vergleich. `nil`: kein Vergleich.
    public var vorherOrdner: URL?
    /// Ohne lesbares Manifest in `vorherOrdner` bricht der Lauf ab. Nur der allererste Lauf hat keins.
    public var vergleichPflicht = false
    public var signierer: Signierer?
    public var basisURL: String
    public var gueltigAbApp: String
    public var jetzt: @Sendable () -> Date
    public var kompilierer: any RegelKompilierer
    public var selektorPruefer: any SelectorVerifying
    public var settings: ConverterSettings
    /// Extensions, in denen Regeln liegen. Aus ihnen folgen die Ziele der Ausnahmen.
    public var ziele: [ContentBlockerExtension]
    public var budget: RuleBudget
    /// Wie Safari die Regeln bekommt: gleiche Wirkung, schneller gebaut.
    public var schreibweise: Schreibweise
    /// Kommt eine Datei der App mit allen Teilen über so viele Bytes, bricht der Lauf ab. Unter der Grenze der App (15 MB, `RuleBudget`): Sie hängt eigene Regeln,
    /// Websites und ausgeblendete Elemente an und nähme die Datei sonst nicht mehr an.
    public var dateiGrenze: Int
    /// Freigaben von Hand: Teil oder Extension mit der erwarteten Zahl der Regeln.
    public var freigaben: [String: Int]
    public var groessenFreigabe: Set<String>
    /// Mehr ungültige Selektoren (Anteil an allen Ausblendzeilen) stoppen den Lauf.
    public var hoechstAnteilUngueltigeSelektoren: Double
    public var rohAusgeben: Bool
    public var wirkungsfaelle: Bool
    public var ladeVersuche: Int
    public var ladePause: Duration
    public var ladeZeitgrenze: TimeInterval
    /// Nur diese Quellen laden und verarbeiten (für Teilläufe). `nil`: alle.
    public var nur: Set<String>?
    public var log: @Sendable (String) -> Void
    /// Lässt Regeln weg, statt abzubrechen, wenn «Ads» über die Grenze der App kommt (`AdsReserve`). `nil`: aus.
    public var adsReserve: AdsReserve?
    /// Nur zum Prüfen der Abwehr: Der Lauf bricht nach dieser Stufe absichtlich ab, so, als wäre sie gescheitert.
    public var testfehler: Stufe?

    public init(
        registry: SourceRegistry, herkunft: Herkunft = .github, cacheOrdner: URL, arbeitsOrdner: URL, ausgabeOrdner: URL,
        vorherOrdner: URL? = nil, signierer: Signierer? = nil, basisURL: String = "https://filters.invalid/release/",
        gueltigAbApp: String = "1.0", jetzt: @escaping @Sendable () -> Date = { Date() },
        kompilierer: any RegelKompilierer = ImProzessKompilierer(), selektorPruefer: any SelectorVerifying = WebKitSelectorVerifier(),
        settings: ConverterSettings = .standard,
        ziele: [ContentBlockerExtension] = [.ads, .privacy, .regional, .cookies, .annoyances, .social],
        budget: RuleBudget = .standard, schreibweise: Schreibweise = .standard, dateiGrenze: Int = 14_000_000, freigaben: [String: Int] = [:], groessenFreigabe: Set<String> = [],
        hoechstAnteilUngueltigeSelektoren: Double = 0.005, rohAusgeben: Bool = false, wirkungsfaelle: Bool = true,
        ladeVersuche: Int = 3, ladePause: Duration = .seconds(5), ladeZeitgrenze: TimeInterval = 60, nur: Set<String>? = nil, eigenerOrdner: URL? = nil,
        log: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.registry = registry
        self.herkunft = herkunft
        self.cacheOrdner = cacheOrdner
        self.arbeitsOrdner = arbeitsOrdner
        self.ausgabeOrdner = ausgabeOrdner
        self.vorherOrdner = vorherOrdner
        self.signierer = signierer
        self.basisURL = basisURL
        self.gueltigAbApp = gueltigAbApp
        self.jetzt = jetzt
        self.kompilierer = kompilierer
        self.selektorPruefer = selektorPruefer
        self.settings = settings
        self.ziele = ziele
        self.budget = budget
        self.schreibweise = schreibweise
        self.dateiGrenze = dateiGrenze
        self.freigaben = freigaben
        self.groessenFreigabe = groessenFreigabe
        self.hoechstAnteilUngueltigeSelektoren = hoechstAnteilUngueltigeSelektoren
        self.rohAusgeben = rohAusgeben
        self.wirkungsfaelle = wirkungsfaelle
        self.ladeVersuche = ladeVersuche
        self.ladePause = ladePause
        self.ladeZeitgrenze = ladeZeitgrenze
        self.nur = nur
        self.eigenerOrdner = eigenerOrdner
        self.log = log
    }
}

/// Ein Fehler, der den Lauf abbricht. Der Exit-Code sagt dem Aufrufer (und der Aktion), in welcher Stufe es war.
public struct PipelineFehler: Error, CustomStringConvertible, Sendable {
    public let stufe: Stufe
    public let text: String
    public let exitCode: Int32
    /// Sprachlisten, an denen es allein liegt. Nimmt man sie heraus, geht der Lauf weiter (`umwandelnUndPruefen`). Leer: Der Lauf bricht ab.
    public let sprachen: [Ausfall]

    public init(_ stufe: Stufe, _ text: String, exitCode: Int32? = nil, sprachen: [Ausfall] = []) {
        self.sprachen = sprachen
        self.stufe = stufe
        self.text = text
        self.exitCode = exitCode ?? Self.standardCode(stufe)
    }

    public var description: String { "\(stufe.name): \(text)" }

    public static func standardCode(_ s: Stufe) -> Int32 {
        switch s {
        case .laden: 20
        case .umwandeln: 30
        case .pruefen: 40
        case .ausgeben: 50
        }
    }

    /// Lizenzzeile oder Lizenzdatei geändert, Herkunft eines Stücks ungeklärt: eigener Code, damit die Aktion es anders meldet.
    public static let lizenzCode: Int32 = 21
    /// Nichts geändert, nichts veröffentlicht. Kein Fehler.
    public static let unveraendertCode: Int32 = 10
}
