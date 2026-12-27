import FilterModel

/// Stufe «laden»: `quellen.json` lesen, Dateien vom selben Commit holen, auf Plausibilität prüfen,
/// zwischenspeichern. Alles läuft über `Herkunft`, damit die Tests und `--lokal` gegen einen lokalen Server arbeiten.
public enum FilterSource {
    public static let stage = Stage.load
    public static let isBuilt = true
}
