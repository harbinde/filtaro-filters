import FilterModel
import Foundation

/// Hält eine Sprachliste bei dem, was der Schalter in der App verspricht: Werbung in dieser Sprache. Jede Sprachliste enthält daneben ein
/// paar Regeln gegen anderes, und manche Regel ohne Website passt auch auf Seiten, für die sie nie gedacht war.
///
/// Weg fallen, je Zeile entschieden:
/// - `seite`: Sperren ganzer Seiten (`$document`, `$all`).
/// - `thema`: Cookie-Hinweise, Newsletter, Chats, Mitteilungen, Bezahlschranken, Hinweise gegen Werbeblocker.
/// - `geruest`: Regeln, die ein Grundelement der Seite oder jeden Baustein des Inhalts ausblenden (`#sidebar`, `video`, `.wp-block-image`). Dort steht nie nur Werbung.
/// - `allgemein`: Regeln ohne Website, die kein Wort für Werbung tragen. Sie gelten auf jeder Seite im Netz. Sperren eines Hosts (`||host^`)
///   gehören nicht dazu, der Host ist ihr Ziel.
///
/// Ausnahmen bleiben immer: Sie sperren nichts, sie halten Seiten ganz.
public struct NurWerbung: Sendable {
    public enum Grund: String, CaseIterable, Sendable, Comparable {
        case seite, thema, geruest, allgemein
        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    private let worte: [String]
    private let ganze: Set<String>

    /// `werbewoerter`: Wörter der Sprache, als Teil eines Wortes gesucht. Mit `=` davor nur als ganzes Wort (`=pub`).
    public init(werbewoerter: [String] = []) {
        let klein = werbewoerter.map { $0.lowercased() }
        worte = Self.werbung + klein.filter { !$0.hasPrefix("=") }
        ganze = Self.kurz.union(klein.filter { $0.hasPrefix("=") }.map { String($0.dropFirst()) })
    }

    /// Teile von Wörtern, die in Adressen und Selektoren für Werbung stehen, dazu Namen von Werbenetzen. Kein Wort, das auch anderes meint
    /// (`popup`, `partner`, `leaderboard`, `native`): Eine Regel ohne Website braucht mehr als eine Vermutung.
    static let werbung = [
        "advert", "adverti", "adserv", "adserw", "adunit", "adspace", "adslot", "adbox", "adhold", "adlabel", "adwrap", "adplace", "adbanner", "adblokk", "adcontainer",
        "adsense", "adsby", "adform", "adocean", "adnuntius", "admanager", "adrotate", "advads", "adtech", "aswift", "googlead", "doubleclick", "googlesyndication", "dfp",
        "banner", "baner", "bannier", "sponsor", "sponser", "commercial", "skyscraper", "billboard", "megaboard", "popunder", "clicktag", "affiliat",
        "taboola", "outbrain", "criteo", "smartad", "tradedoubler", "adtraction", "strossle", "plista",
        "casino", "kasino", "bet365", "betano", "unibet",
        "publicid", "publicit", "anunci", "annons", "annonc", "reklam", "reklām", "reclam", "rekla", "werbung", "werbe", "promo",
    ]

    /// Ganze Wörter, auch in zusammengesetzten Namen: `topAd`, `ads_right`, `div-ad-1`.
    static let kurz: Set<String> = ["ad", "ads", "adv", "advs", "bnr", "mpu"]

    static let themen = [
        "cookie", "gdpr", "consent", "onetrust", "newsletter", "nieuwsbrief", "hirlevel", "uutiskirje", "nyhetsbrev", "subscribe", "mailchimp",
        "livechat", "live-chat", "zopim", "tawk.to", "chatwidget", "chat-widget", "smartsupp", "intercom", "onesignal", "push-notif", "push_notif", "notification-popup",
        "webpush", "pushpush", "paywall", "piano-", "adblock-warn", "adblock-mess", "adblock-detect", "adblock-notice", "adblock-modal", "blockadblock", "grecaptcha",
    ]

    /// Trägt der Text ein Wort für Werbung?
    func istWerbung(_ text: String) -> Bool {
        let klein = text.lowercased()
        return worte.contains(where: klein.contains) || Self.woerter(text).contains(where: ganze.contains) || klein.contains(Self.groesse)
    }

    /// Grösse einer Anzeige: `300x250`, `728x90`.
    nonisolated(unsafe) private static let groesse = #/(?:^|[^0-9])(?:88|120|125|160|180|200|234|240|250|300|320|336|468|580|600|728|930|970|980)[x_*](?:31|50|60|90|100|125|150|180|200|240|250|280|300|320|400|600)(?![0-9])/#

    /// Schneidet an allem, was kein Buchstabe ist, und zwischen klein und gross.
    static func woerter(_ text: String) -> [String] {
        var out: [String] = [], wort = "", vorherKlein = false
        for c in text.unicodeScalars {
            let gross = (65...90).contains(c.value), klein = (97...122).contains(c.value)
            if !gross && !klein || (gross && vorherKlein) {
                if !wort.isEmpty { out.append(wort.lowercased()); wort = "" }
            }
            if gross || klein { wort.unicodeScalars.append(c) }
            vorherKlein = klein
        }
        if !wort.isEmpty { out.append(wort.lowercased()) }
        return out
    }

    func istAnderesThema(_ text: String) -> Bool {
        // `noconsent` heisst die Fläche einer Anzeige, die ohne Einwilligung leer bleibt.
        var rest = text.lowercased().replacingOccurrences(of: "noconsent", with: " ")
        guard Self.themen.contains(where: rest.contains) else { return false }
        for t in Self.themen { rest = rest.replacingOccurrences(of: t, with: " ") }
        return !istWerbung(rest)
    }

    nonisolated(unsafe) private static let anhang = #/(?::not\((?:body|html|:empty|,|\ )+\))+$/#
    nonisolated(unsafe) private static let element = #/^(?:body|html|main|article|aside|nav|header|footer|video|section)$/#
    nonisolated(unsafe) private static let rahmen = #/^[a-z]*[#.](?:top|(?:main|page|site|left|right)?[-_]?(?:header|footer|content|main|wrapper|container|page|article|secondary|menu|nav|navbar|body|col(?:umn)?|side-?bar(?:[-_]?[0-9])?)s?(?:[-_]?(?:right|left|wrapper|container|area|inner|main))?)$/#

    /// Bausteine des Inhalts aus verbreiteten Baukästen: Bilder, Überschriften, Abschnitte eines Artikels.
    nonisolated(unsafe) private static let inhalt = #/^[a-z]*(?:\.(?:wp-block-(?:image|heading|paragraph|group|columns?)|wp-(?:element-)?caption|elementor-(?:element|section|column|widget|widget-image)|wpb_(?:content_element|wrapper|column|row)|e-con(?:-full)?|(?:entry|post|article|td-post)-content|attachment-(?:large|medium|full)|size-(?:large|medium|full)))+$/#

    /// Der Selektor meint nichts als ein Grundelement der Seite.
    static func istGeruest(_ selektor: String) -> Bool {
        let s = selektor.lowercased().replacing(anhang, with: "").trimmingCharacters(in: .whitespaces)
        return s.wholeMatch(of: element) != nil || s.wholeMatch(of: rahmen) != nil || s.wholeMatch(of: inhalt) != nil
    }

    /// `true`, wenn die Bedingung keine Website nennt. Eine ganze Endung (`no`, `dk`) zählt nicht als Website.
    static func ohneWebsite(_ d: DomainScope) -> Bool { !d.include.contains { $0.wildcardTLD || $0.name.contains(".") } }

    /// Ein Muster ohne `||`, das trotzdem mit einem Host beginnt: `beispiel.example/pfad`.
    nonisolated(unsafe) private static let hostVorn = #/^(?:\|?https?:\/\/)?[a-z0-9-]+(?:\.[a-z0-9-]+)+[\/^]/#

    /// Ein Muster mit `||` und Platzhalter im Host, das trotzdem einen Namen nennt: `||beispiel.*/pfad`, `||*.beispiel.example^`. Nicht `||*/pfad`.
    nonisolated(unsafe) private static let hostMitStern = #/^\|\|[^\/^]*[a-z0-9-]{3,}\.(?:\*|[a-z]{2,})/#

    /// Warum die Zeile wegfällt, `nil`: Sie bleibt.
    public func grund(_ zeile: ParsedLine) -> Grund? {
        switch zeile {
        case .ignored, .unsupported: return nil
        case let .network(f, _):
            guard !f.isException, !f.badfilter else { return nil }
            if f.types?.contains(.document) == true { return .seite }
            switch f.pattern {
            case let .host(host, path):
                return istAnderesThema(host + path) ? .thema : nil
            case let .plain(muster), let .regex(muster):
                if istAnderesThema(muster) { return .thema }
                if !Self.ohneWebsite(f.domains) { return nil }
                let klein = muster.lowercased()
                if klein.prefixMatch(of: Self.hostVorn) != nil || klein.prefixMatch(of: Self.hostMitStern) != nil { return nil }
                return istWerbung(muster) ? nil : .allgemein
            }
        case let .hide(h, _):
            guard !h.isException else { return nil }
            if Self.istGeruest(h.selector) { return .geruest }
            if istAnderesThema(h.selector) { return .thema }
            return Self.ohneWebsite(h.domains) && !istWerbung(h.selector) ? .allgemein : nil
        }
    }
}
