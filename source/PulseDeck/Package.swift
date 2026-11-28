// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "PulseDeck",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "PulseDeckCore", targets: ["PulseDeckCore"]),
        .library(name: "PulseDeckMac", targets: ["PulseDeckMac"]),
        .executable(name: "PulseDeck", targets: ["PulseDeckApp"]),
        .executable(name: "pulsedeck-hook", targets: ["PulseDeckHook"]),
        .executable(name: "PulseDeckTests", targets: ["PulseDeckTests"])
    ],
    targets: [
        .target(name: "PulseDeckCore"),
        .target(name: "CPulseDeckSensors", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation"), .linkedLibrary("dl")]),
        .target(name: "PulseDeckMac", dependencies: ["PulseDeckCore", "CPulseDeckSensors"],
                resources: [.copy("Resources/PulseDeckAvatar.png")]),
        .executableTarget(name: "PulseDeckApp", dependencies: ["PulseDeckCore", "PulseDeckMac"]),
        .executableTarget(name: "PulseDeckHook", dependencies: ["PulseDeckCore", "PulseDeckMac"]),
        .executableTarget(name: "PulseDeckTests", dependencies: ["PulseDeckCore", "PulseDeckMac"], path: "Tests")
    ]
)
