// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EmulatorAudio",
    platforms: [.macOS(.v14)],
    products: [.library(name: "EmulatorAudio", targets: ["EmulatorAudio"])],
    targets: [
        .target(name: "EmulatorAudio"),
        .testTarget(name: "EmulatorAudioTests", dependencies: ["EmulatorAudio"])
    ]
)
