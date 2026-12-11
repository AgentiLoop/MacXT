// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeXTTurboMemoryController",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeXTTurboMemoryController", targets: ["NeXTTurboMemoryController"])],
    targets: [
        .target(name: "NeXTTurboMemoryController"),
        .testTarget(name: "NeXTTurboMemoryControllerTests", dependencies: ["NeXTTurboMemoryController"])
    ]
)
