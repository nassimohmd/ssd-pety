// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SSDCatalog",
    platforms: [.macOS("26.0")],
    targets: [
        // Pure logic: models, scanning, search, clean-up rules, sync client.
        .target(name: "CatalogCore", path: "Sources/CatalogCore"),
        // The menu bar app and dashboard.
        .executableTarget(
            name: "SSDCatalog",
            dependencies: ["CatalogCore"],
            path: "Sources/SSDCatalog",
            linkerSettings: [
                .linkedFramework("DiskArbitration"),
                .linkedFramework("IOKit"),
                .linkedFramework("CoreServices"),
            ]
        ),
        .testTarget(name: "CatalogCoreTests", dependencies: ["CatalogCore"], path: "Tests/CatalogCoreTests"),
    ],
    swiftLanguageModes: [.v5]
)
