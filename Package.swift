// swift-tools-version:5.10
// NETORA — local-first network & data usage monitor for macOS.
//
// Open this file (or the NETORA folder) in Xcode 15+ to get a full project.
// From a terminal: `swift build`, `swift test`, `scripts/build_app.sh`.

import PackageDescription

let package = Package(
    name: "NETORA",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "NETORA", targets: ["NETORA"]),
        .library(name: "NetoraCore", targets: ["NetoraCore"])
    ],
    targets: [
        // Pure, testable logic: counters, attribution, SQLite, aggregation, reports, plans, alerts.
        .target(
            name: "NetoraCore",
            path: "Sources/NetoraCore",
            exclude: ["Database/schema.sql"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        // The SwiftUI / AppKit menu bar application.
        .executableTarget(
            name: "NETORA",
            dependencies: ["NetoraCore"],
            path: "Sources/NETORA",
            exclude: ["Resources"],
            linkerSettings: [
                .linkedFramework("CoreWLAN"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications")
            ]
        ),
        .testTarget(
            name: "NetoraCoreTests",
            dependencies: ["NetoraCore"],
            path: "Tests/NetoraCoreTests"
        )
    ],
    swiftLanguageVersions: [.v5]
)
