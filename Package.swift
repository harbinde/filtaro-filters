// swift-tools-version: 6.2
import PackageDescription

// Filter-Pipeline: lädt Filterlisten, zerlegt sie, wandelt sie in Safari-Regeln um, prüft und veröffentlicht sie.
// Keine fremden Abhängigkeiten.
let strikt: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "filters",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "filtaro-filter", targets: ["filtaro-filter"]),
    ],
    targets: [
        .target(name: "SafariRules", swiftSettings: strikt),
        .target(name: "FilterModel", dependencies: ["SafariRules"], swiftSettings: strikt),
        .target(name: "FilterSource", dependencies: ["FilterModel", "SafariRules"], swiftSettings: strikt),
        .target(name: "FilterSyntax", dependencies: ["FilterModel"], swiftSettings: strikt),
        .target(name: "FilterConvert", dependencies: ["FilterModel", "SafariRules"], swiftSettings: strikt),
        .target(
            name: "FilterVerify", dependencies: ["FilterModel", "SafariRules", "FilterSource", "FilterSyntax", "FilterConvert"],
            swiftSettings: strikt
        ),
        .target(
            name: "FilterPublish", dependencies: ["FilterModel", "SafariRules", "FilterSource", "FilterConvert", "FilterVerify"],
            swiftSettings: strikt
        ),
        .target(
            name: "FilterPipeline",
            dependencies: ["FilterModel", "SafariRules", "FilterSource", "FilterSyntax", "FilterConvert", "FilterVerify", "FilterPublish"],
            swiftSettings: strikt
        ),
        .executableTarget(
            name: "filtaro-filter",
            dependencies: ["FilterModel", "FilterSource", "FilterSyntax", "FilterConvert", "FilterVerify", "FilterPublish", "FilterPipeline"],
            swiftSettings: strikt
        ),
    ],
    swiftLanguageModes: [.v6]
)
