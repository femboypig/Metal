// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MetalModules",
    platforms: [.iOS(.v15), .macOS(.v14)],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "Player", targets: ["Player"]),
        .library(name: "Library", targets: ["Library"]),
        .library(name: "Bridge", targets: ["Bridge"])
    ],
    targets: [
        .target(name: "Core", path: "Core"),
        .target(name: "Player", dependencies: ["Core"], path: "Player"),
        .target(name: "Library", dependencies: ["Core"], path: "Library"),
        .target(name: "Bridge", path: "Bridge")
    ]
)
