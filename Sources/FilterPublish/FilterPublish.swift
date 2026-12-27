import FilterModel

/// Stufe «ausgeben»: Teil-Dateien, Manifest, SHA-256, Ed25519-Signatur,
/// Vergleich mit der letzten Ausgabe, Bericht. Veröffentlicht nichts: Das Hochladen bleibt der Aktion überlassen.
public enum FilterPublish {
    public static let stage = Stage.publish
    public static let isBuilt = true
}
