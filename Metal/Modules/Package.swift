// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MetalModules",
    platforms: [.iOS(.v15), .macOS(.v14)],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "Index", targets: ["Index"]),
        .library(name: "Match", targets: ["Match"]),
        .library(name: "Audio", targets: ["Audio"]),
        .library(name: "Player", targets: ["Player"]),
        .library(name: "Library", targets: ["Library"]),
        .library(name: "Bridge", targets: ["Bridge"])
    ],
    targets: [
        .target(name: "Core", path: "Core"),
        .target(name: "Index", dependencies: ["Core", "Audio"], path: "Index"),
        .target(name: "Match", dependencies: ["Core", "Audio"], path: "Match"),
        .target(name: "Audio", dependencies: ["Core"], path: "Audio"),
        .target(name: "Player", dependencies: ["Core"], path: "Player"),
        .target(name: "Library", dependencies: ["Core"], path: "Library"),
        .target(name: "Bridge", path: "Bridge")
    ]
)
