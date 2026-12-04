// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MetalModules",
    platforms: [.iOS(.v15), .macOS(.v14)],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "MatchUI", targets: ["MatchUI"]),
        .library(name: "Design", targets: ["Design"]),
        .library(name: "Lyrics", targets: ["Lyrics"]),
        .library(name: "Index", targets: ["Index"]),
        .library(name: "Match", targets: ["Match"]),
        .library(name: "Audio", targets: ["Audio"]),
        .library(name: "Player", targets: ["Player"]),
        .library(name: "PlayerUI", targets: ["PlayerUI"]),
        .library(name: "Library", targets: ["Library"]),
        .library(name: "Bridge", targets: ["Bridge"])
    ],
    targets: [
        .target(name: "Core", path: "Core"),
        .target(name: "MatchUI", dependencies: ["Core", "Design", "Match", "Audio"], path: "MatchUI"),
        .target(name: "Design", dependencies: [], path: "Design"),
        .target(name: "Lyrics", dependencies: ["Audio", "Core"], path: "Lyrics"),
        .target(name: "Index", dependencies: ["Core", "Audio"], path: "Index"),
        .target(name: "Match", dependencies: ["Core", "Audio"], path: "Match"),
        .target(name: "Audio", dependencies: ["Core"], path: "Audio"),
        .target(name: "Player", dependencies: ["Core"], path: "Player"),
        .target(name: "PlayerUI", dependencies: ["Design"], path: "PlayerUI"),
        .target(name: "Library", dependencies: ["Core", "Design"], path: "Library"),
        .target(name: "Bridge", path: "Bridge")
    ]
)
