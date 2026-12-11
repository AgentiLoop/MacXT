// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EmulatorMedia",
    platforms: [.macOS(.v14)],
    products: [.library(name: "EmulatorMedia", targets: ["EmulatorMedia"]), .library(name: "EmulatorMediaHost", targets: ["EmulatorMediaHost"])],
    dependencies: [],
    targets: [
        .target(name: "EmulatorMedia", dependencies: []),
        .target(name: "EmulatorMediaHost", dependencies: ["EmulatorMedia"]),
        .testTarget(name: "EmulatorMediaTests", dependencies: ["EmulatorMedia"])
    ]
)
