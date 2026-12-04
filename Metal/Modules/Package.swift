// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MetalModules",
    platforms: [.iOS(.v15), .macOS(.v14)],
    products: [
        .library(name: "Core", targets: ["Core"]),
        .library(name: "Bridge", targets: ["Bridge"])
    ],
    targets: [
        .target(name: "Core", path: "Core"),
        .target(name: "Bridge", path: "Bridge")
    ]
)
