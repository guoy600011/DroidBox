// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DroidBox",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "DroidBox", targets: ["DroidBox"])
    ],
    targets: [
        .executableTarget(
            name: "DroidBox",
            path: "Sources/DroidBox",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Carbon"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("Network"),
                .linkedFramework("CoreLocation")
            ]
        )
    ]
)
