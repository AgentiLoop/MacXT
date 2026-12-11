// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeXTHardclock",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeXTHardclock", targets: ["NeXTHardclock"])],
    targets: [
        .target(name: "NeXTHardclock"),
        .testTarget(name: "NeXTHardclockTests", dependencies: ["NeXTHardclock"])
    ]
)
