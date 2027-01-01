import AppKit
import FilterConvert
import FilterModel
import FilterPipeline
import FilterPublish
import FilterSource
import FilterSyntax
import FilterVerify
import Foundation
import SafariRules

/// `filtaro-filter`: Kommandozeile der Filter-Pipeline.
///
/// Exit-Codes: 0 gut, 10 nichts geändert (nichts veröffentlicht), 20 Laden, 21 Lizenzzeile geändert, 30 Umwandeln, 40 Prüfen,
/// 50 Ausgeben (Vergleich, Signatur, Nachprüfung), 64 falscher Aufruf, 70 interner Fehler.
///
/// Scheitert nur eine Sprachliste, ist das kein Fehler: Der Lauf nimmt ihre Regeln aus der letzten Ausgabe, meldet es und schreibt `<arbeit>/hinweise.txt`.

func printErr(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

let hilfeText = """
    Aufruf: filtaro-filter <Unterbefehl> [Optionen]

    Unterbefehle (jeder holt die Stufen davor nach, laden und umwandeln im Zwischenspeicher):
      laden       Listen aus quellen.json laden, auf Plausibilität prüfen, zwischenspeichern
      umwandeln   dazu zerlegen und in Safari-Regeln umwandeln, Bilanz je Quelle
      pruefen     dazu Selektoren, Zusammensetzen, Budget, Kompilieren mit Zeitgrenze, Wirkungsfälle
      ausgeben    dazu Teil-Dateien, Manifest, Signatur, Vergleich, Bericht (schreibt nur, wenn alles davor gut war)
      alles       laden bis ausgeben
      nachpruefen einen heruntergeladenen Satz so prüfen, wie die App es täte (--satz <Ordner> --oeffentlich <Schlüssel in Base64>)
      beispiele   Zahl der gemeinsamen Beispiele zeigen
      hilfe       diese Hilfe

    Optionen:
      --quellen <Datei>          quellen.json (Standard ./quellen.json)
      --arbeit <Ordner>          Zwischenspeicher und Hilfsdateien (Standard $FILTARO_ARBEIT oder ./arbeit)
      --ausgabe <Ordner>         Zielordner des Satzes (Standard <arbeit>/ausgabe)
      --vorher <Ordner>          letzte Ausgabe zum Vergleich (Standard: der Ausgabeordner, falls er ein Manifest hat). Ausdrücklich genannt,
                                 muss dort ein lesbares Manifest liegen, sonst bricht der Lauf ab
      --ohne-vorher              ohne Vergleich, nur für den allerersten Lauf
      --lokal <Ordner>           gegen die vorhandenen Listen laden: ein lokaler Server liefert sie wie GitHub (ein Unterordner je Quelle)
      --nur <id,id>              nur diese Quellen
      --schluessel-datei <Pfad>  Datei mit dem privaten Schlüssel (Base64, 32 Bytes); sonst FILTARO_SIGNING_KEY oder FILTARO_SIGNING_KEY_FILE
      --schluessel-id <Kennung>  Kennung im Manifest (Standard 2027a)
      --testschluessel           Wegwerfschlüssel erzeugen oder wiederverwenden (privat in <arbeit>/schluessel/, öffentlich nach <ausgabe>/testschluessel.pub)
      --basis-url <URL>          Adresse der Teile im Manifest ({VERSION} wird durch die Versionsnummer ersetzt)
      --roh                      zusätzlich die entpackten Teile in <ausgabe>/roh/
      --freigabe <teil>=<zahl>   Einbruch oder Zuwachs von Hand freigeben (wiederholbar)
      --groessen-freigabe <id>   Quelle darf ausserhalb von 50 bis 200 % der letzten Grösse liegen (wiederholbar)
      --testfehler <stufe>       nur zum Prüfen der Abwehr: nach dieser Stufe (laden, umwandeln, pruefen) absichtlich scheitern
      --max-bytes <n>            Obergrenze der Bytes je Datei (Standard: die Grenze des Budgets)
      --max-regeln <n>           Obergrenze der Regeln je Datei (Standard: die Grenze des Budgets). Nur zum Prüfen: Die App hat ihre eigene
      --ziel-bytes <n>           So gross darf eine Datei der App durch das Umschreiben werden (Standard 11000000, 0: nichts umschreiben)
      --datei-grenze <n>         Ab so vielen Bytes bricht der Lauf ab, je Datei der App mit allen Teilen (Standard 14000000)
      --ads-reserve              kommt «Ads» über die Grenze der App, Regeln weglassen und melden statt abbrechen (ohne den Schalter: Abbruch)
      --kompilier-zeitgrenze <s> Zeitgrenze je Kompilieren, Standard 60
      --ohne-wirkung             Wirkungsfälle auslassen
      --versuche <n>, --pause <s>, --zeitgrenze <s>   Laden
    """

struct Aufruf {
    var befehl: String
    var werte: [String: [String]] = [:]
    var schalter: Set<String> = []

    func wert(_ n: String) -> String? { werte[n]?.last }
}

let schalterNamen: Set<String> = ["--ohne-vorher", "--testschluessel", "--roh", "--ohne-wirkung", "--ohne-prozess", "--ads-reserve"]

func parse(_ args: [String]) -> Aufruf? {
    guard let befehl = args.first else { return nil }
    var a = Aufruf(befehl: befehl)
    var i = 1
    while i < args.count {
        let n = args[i]
        guard n.hasPrefix("--") else { printErr("Unerwartet: \(n)"); return nil }
        if schalterNamen.contains(n) { a.schalter.insert(n); i += 1; continue }
        guard i + 1 < args.count else { printErr("\(n) braucht einen Wert"); return nil }
        a.werte[n, default: []].append(args[i + 1])
        i += 2
    }
    return a
}

func ordner(_ pfad: String) -> URL { URL(fileURLWithPath: (pfad as NSString).expandingTildeInPath).standardizedFileURL }

func kompilierDatei(_ pfad: String) async -> Int32 {
    guard let daten = try? Data(contentsOf: URL(fileURLWithPath: pfad)) else { printErr("Datei nicht lesbar: \(pfad)"); return 2 }
    let e = await ImProzessKompilierer().kompiliere(daten, name: "kind")
    switch e.ausgang {
    case .ok: print("ok"); return 0
    case let .fehler(m): print("FEHLER \(m)"); return 1
    case let .absturz(m): print("ABSTURZ \(m)"); return 2
    case .zeitgrenze: return 3
    }
}

func baueOptionen(_ a: Aufruf, spiegel: inout LokalerSpiegel?) throws -> PipelineOptionen {
    let quellen = ordner(a.wert("--quellen") ?? "quellen.json")
    let registry = try SourceRegistry.lade(von: quellen)
    let arbeit = ordner(a.wert("--arbeit") ?? ProcessInfo.processInfo.environment["FILTARO_ARBEIT"] ?? "arbeit")
    let ausgabe = ordner(a.wert("--ausgabe") ?? arbeit.appendingPathComponent("ausgabe").path)
    try FileManager.default.createDirectory(at: arbeit, withIntermediateDirectories: true)

    var herkunft = Herkunft.github
    var pause: Duration = .seconds(Int(a.wert("--pause") ?? "5") ?? 5)
    if let lokal = a.wert("--lokal") {
        let s = try LokalerSpiegel(registry: registry, listen: ordner(lokal))
        spiegel = s
        herkunft = s.herkunft
        pause = .milliseconds(200)
    }

    var vorher: URL? = nil
    if !a.schalter.contains("--ohne-vorher") {
        let kandidat = a.wert("--vorher").map(ordner) ?? ausgabe
        if a.wert("--vorher") != nil || FileManager.default.fileExists(atPath: kandidat.appendingPathComponent("manifest.json").path) { vorher = kandidat }
    }

    let kennung = a.wert("--schluessel-id") ?? "2027a"
    var signierer: Signierer? = nil
    if a.schalter.contains("--testschluessel") {
        let privat = arbeit.appendingPathComponent("schluessel/test.key")
        let oeffentlich = arbeit.appendingPathComponent("schluessel/test.pub")
        signierer = try Signierer.wegwerfschluessel(kennung: a.wert("--schluessel-id") ?? "test-1", dateiPrivat: privat, dateiOeffentlich: oeffentlich)
    } else if let s = try? Signierer.ausUmgebung(kennung: kennung, datei: a.wert("--schluessel-datei")) {
        signierer = s
    }

    var freigaben: [String: Int] = [:]
    for f in a.werte["--freigabe"] ?? [] {
        let t = f.split(separator: "=", maxSplits: 1).map(String.init)
        guard t.count == 2, let n = Int(t[1]) else { throw PipelineFehler(.ausgeben, "--freigabe erwartet <teil>=<zahl>, bekam \(f)", exitCode: 64) }
        freigaben[t[0]] = n
    }
    var budget = RuleBudget.standard
    if let m = a.wert("--max-bytes").flatMap(Int.init) {
        budget = RuleBudget(totalRules: budget.totalRules, maxMatchAllConditionalRules: budget.maxMatchAllConditionalRules, maxBytes: m)
    }
    if let m = a.wert("--max-regeln").flatMap(Int.init) {
        budget = RuleBudget(totalRules: m, maxMatchAllConditionalRules: budget.maxMatchAllConditionalRules, maxBytes: budget.maxBytes)
    }
    let kompilierer: any RegelKompilierer
    if a.schalter.contains("--ohne-prozess") {
        kompilierer = ImProzessKompilierer()
    } else {
        kompilierer = ProzessKompilierer(
            programm: Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0]),
            zeitgrenze: .seconds(Int(a.wert("--kompilier-zeitgrenze") ?? "60") ?? 60), arbeitsOrdner: arbeit.appendingPathComponent("tmp"))
    }
    var nur: Set<String>? = nil
    if let n = a.wert("--nur") { nur = Set(n.split(separator: ",").map(String.init)) }

    var testfehler: Stufe? = nil
    if let t = a.wert("--testfehler") {
        guard let stufe = Stufe.allCases.first(where: { $0.name == t }), stufe != .ausgeben else {
            throw PipelineFehler(.laden, "--testfehler erwartet laden, umwandeln oder pruefen, bekam \(t)", exitCode: 64)
        }
        testfehler = stufe
    }

    var optionen = PipelineOptionen(
        registry: registry, herkunft: herkunft, cacheOrdner: arbeit.appendingPathComponent("cache"),
        arbeitsOrdner: arbeit.appendingPathComponent("tmp"), ausgabeOrdner: ausgabe, vorherOrdner: vorher, signierer: signierer,
        basisURL: a.wert("--basis-url") ?? "https://filters.invalid/release/", kompilierer: kompilierer, budget: budget, freigaben: freigaben,
        groessenFreigabe: Set(a.werte["--groessen-freigabe"] ?? []), rohAusgeben: a.schalter.contains("--roh"),
        wirkungsfaelle: !a.schalter.contains("--ohne-wirkung"), ladeVersuche: Int(a.wert("--versuche") ?? "3") ?? 3, ladePause: pause,
        ladeZeitgrenze: TimeInterval(a.wert("--zeitgrenze") ?? "60") ?? 60, nur: nur, eigenerOrdner: quellen.deletingLastPathComponent(),
        log: { printErr($0) })
    optionen.testfehler = testfehler
    if a.schalter.contains("--ads-reserve") { optionen.adsReserve = AdsReserve() }
    if let z = a.wert("--ziel-bytes").flatMap(Int.init) { optionen.schreibweise.zielBytes = z }
    if let g = a.wert("--datei-grenze").flatMap(Int.init) { optionen.dateiGrenze = g }
    optionen.vergleichPflicht = a.wert("--vorher") != nil
    return optionen
}

func zeige(_ r: LaufErgebnis, bis: Stufe, laufSekunden: Double) {
    if let g = r.geladen {
        print("\nGeladen: \(g.sources.count) Quellen, \(g.sources.reduce(0) { $0 + $1.files.count }) Dateien, \(g.sources.reduce(0) { $0 + $1.bytes }) Bytes")
        for m in g.meldungen { print("  MELDUNG \(m)") }
    }
    for h in r.hinweise { print("  MELDUNG \(h.quelle) (\(h.art)): \(h.text)") }
    if let u = r.umwandlung {
        print("\nUmgewandelt: \(u.zeilen) Zeilen in \(u.ergebnisse.count) Quellen, \(u.teile.count) Teile, \(u.ungueltigeSelektoren) ungültige Selektoren, \(u.sekunden.formatiert) s")
        for (e, c) in zip(u.eingaben, u.ergebnisse) {
            let f = c.conversion.fates.sorted { $0.key < $1.key }.map { "\($0.key.rawValue)=\($0.value)" }.joined(separator: " ")
            print("  \(e.plan.source): \(e.lines.count) Zeilen: \(f)")
        }
    }
    if let p = r.pruefung {
        print("\nGeprüft: \(p.dateien.count) Dateien, \(p.wirkung.filter(\.ok).count) von \(p.wirkung.count) Wirkungsfällen, \(p.sekunden.formatiert) s")
        for d in p.dateien where d.einheit.istAlles {
            print("  \(d.einheit.name): \(d.datei.ruleCount) Regeln, \(d.datei.matchAllConditionalRuleCount) mit .* und Bedingung, \(d.datei.byteCount) Bytes, \(d.kompilierung.beschreibung)")
        }
    }
    switch r.ausgabe {
    case let .geschrieben(satz, z)?:
        print("\nAusgegeben: Version \(z.version), \(z.teile) Teile, \(z.regeln) Regeln, roh \(z.bytesRoh) Bytes, gepackt \(z.bytesGepackt) Bytes, Laufzeit \(laufSekunden.formatiert) s")
        for s in satz.manifest.summen { print("  \(s.extension): \(s.regelnMax) Regeln, \(s.bytesMax) Bytes") }
    case let .unveraendert(v)?:
        print("\nNichts geändert gegenüber Version \(v), nichts veröffentlicht.")
    case nil: break
    }
}

func run(_ args: [String]) async -> Int32 {
    // Der Kindprozess des Kompilierens: eine Datei, kein weiteres Argument.
    if args.first == "kompiliere-datei" {
        guard args.count == 2 else { return 64 }
        return await kompilierDatei(args[1])
    }
    guard let a = parse(args) else { printErr("Aufruf mit `filtaro-filter hilfe` ansehen."); return 64 }
    switch a.befehl {
    case "hilfe", "--help", "-h": print(hilfeText); return 0
    case "nachpruefen":
        guard let satz = a.wert("--satz"), let oeffentlich = a.wert("--oeffentlich") else { printErr("nachpruefen braucht --satz und --oeffentlich"); return 64 }
        do {
            let z = try Nachpruefung.pruefe(ordner: ordner(satz), oeffentlich: oeffentlich)
            print("Satz in Ordnung: Version \(z.version), \(z.teile) Teile, \(z.regeln) Regeln, roh \(z.bytesRoh) Bytes, gepackt \(z.bytesGepackt) Bytes")
            return 0
        } catch {
            printErr("FEHLER \(error)")
            return 50
        }
    case "beispiele":
        print("Zerlegen: \(Beispiele.zerlegen.count) Beispiele, Umwandeln: \(Beispiele.umwandeln.count) Beispiele")
        return 0
    default: break
    }
    let bis: Stufe
    switch a.befehl {
    case "laden": bis = .laden
    case "zerlegen", "umwandeln": bis = .umwandeln
    case "pruefen": bis = .pruefen
    case "ausgeben", "alles": bis = .ausgeben
    default:
        printErr("Unbekannter Unterbefehl: \(a.befehl)\n\n\(hilfeText)")
        return 64
    }
    var spiegel: LokalerSpiegel?
    defer { spiegel?.stop() }
    do {
        let opt = try baueOptionen(a, spiegel: &spiegel)
        // Für die Aktion, auch wenn nichts veröffentlicht wird: je Hinweis eine Zeile `quelle: art`. Leer heisst, alles ist frisch.
        let hinweise = opt.arbeitsOrdner.deletingLastPathComponent().appendingPathComponent("hinweise.txt")
        try? FileManager.default.removeItem(at: hinweise)
        let uhr = ContinuousClock()
        let start = uhr.now
        let r = try await Pipeline(opt).lauf(bis: bis)
        try Data(r.hinweise.map { "\($0.quelle): \($0.art)\n" }.joined().utf8).write(to: hinweise)
        zeige(r, bis: bis, laufSekunden: (uhr.now - start).seconds)
        if a.schalter.contains("--testschluessel"), case .geschrieben? = r.ausgabe, let s = opt.signierer {
            try Data(s.oeffentlichBase64.utf8).write(to: opt.ausgabeOrdner.appendingPathComponent("testschluessel.pub"))
        }
        if case .unveraendert? = r.ausgabe { return PipelineFehler.unveraendertCode }
        return 0
    } catch let e as PipelineFehler {
        printErr("FEHLER \(e)")
        return e.exitCode
    } catch {
        printErr("FEHLER \(error)")
        return 70
    }
}

// WebKit startet nur in einem Prozess mit initialisiertem AppKit (ohne Fenster, ohne Dock-Symbol). Die Hauptschleife bedient
// auch die Aufgaben auf dem MainActor, die die WKWebView braucht.
let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    let code = await run(Array(CommandLine.arguments.dropFirst()))
    exit(code)
}
app.run()
