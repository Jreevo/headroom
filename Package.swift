// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Headroom",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Headroom", targets: ["Headroom"])
    ],
    targets: [
        .executableTarget(
            name: "Headroom",
            path: "Sources/Headroom",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Security")
            ]
        ),
        .testTarget(
            name: "HeadroomTests",
            dependencies: ["Headroom"],
            path: "Tests/HeadroomTests"
        )
    ]
)
