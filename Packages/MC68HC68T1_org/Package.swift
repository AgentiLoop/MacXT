// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MC68HC68T1",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MC68HC68T1", targets: ["MC68HC68T1"])],
    dependencies: [],
    targets: [
        .target(name: "MC68HC68T1", dependencies: []),
        .testTarget(name: "MC68HC68T1Tests", dependencies: ["MC68HC68T1"])
    ]
)
