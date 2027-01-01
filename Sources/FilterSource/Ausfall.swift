import Foundation

/// Eine Sprachliste, die ein Lauf nicht erneuern kann. Sie hält die übrigen Listen nicht auf: Für sie gilt weiter der letzte veröffentlichte Stand.
public struct Ausfall: Sendable, Equatable {
    /// Steht im Manifest, im Bericht und in der Meldung auf GitHub. Die Werte bleiben, wie sie sind.
    public enum Art: String, Sendable, CaseIterable {
        /// Lizenzzeile oder Lizenzdatei geändert.
        case lizenz
        /// Ein Stück fremder Herkunft ist ungeklärt.
        case herkunft
        case nichtErreichbar = "nicht-erreichbar"
        /// Geladen, aber keine brauchbare Liste: HTML, kaputte Zeichen, zu kurz, andere Gliederung.
        case unlesbar
        /// Viel weniger Regeln oder Ausnahmen als im letzten Stand.
        case einbruch
        /// Viel mehr Regeln als im letzten Stand.
        case zuwachs
        /// Die Regeln selbst taugen nicht: Sie sperren eine geschützte Website, Safari nimmt sie nicht an, oder zu viele Selektoren sind ungültig.
        case regeln
    }

    public let id: String
    public let art: Art
    public let grund: String

    public init(id: String, art: Art, grund: String) {
        self.id = id
        self.art = art
        self.grund = grund
    }
}
