// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Bt463RAMDAC",
    platforms: [.macOS(.v14)],
    products: [.library(name: "Bt463RAMDAC", targets: ["Bt463RAMDAC"])],
    targets: [
        .target(name: "Bt463RAMDAC"),
        .testTarget(name: "Bt463RAMDACTests", dependencies: ["Bt463RAMDAC"])
    ]
)
