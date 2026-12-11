// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EmulatorDisplay",
    platforms: [.macOS(.v14)],
    products: [.library(name: "EmulatorDisplay", targets: ["EmulatorDisplay"])],
    targets: [
        .target(name: "EmulatorDisplay"),
        .testTarget(name: "EmulatorDisplayTests", dependencies: ["EmulatorDisplay"])
    ]
)
