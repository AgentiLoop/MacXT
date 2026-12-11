// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeXTKMS",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeXTKMS", targets: ["NeXTKMS"])],
    dependencies: [.package(path: "../EmulatorAudio")],
    targets: [
        .target(name: "NeXTKMS", dependencies: [.product(name: "EmulatorAudio", package: "EmulatorAudio")]),
        .testTarget(name: "NeXTKMSTests", dependencies: ["NeXTKMS"])
    ]
)
