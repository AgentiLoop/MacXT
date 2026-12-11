// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeXTADB",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeXTADB", targets: ["NeXTADB"])],
    targets: [
        .target(name: "NeXTADB"),
        .testTarget(name: "NeXTADBTests", dependencies: ["NeXTADB"])
    ]
)
