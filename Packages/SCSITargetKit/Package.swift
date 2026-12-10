// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SCSITargetKit",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SCSITargetKit", targets: ["SCSITargetKit"])],
    dependencies: [.package(path: "../EmulatorMedia")],
    targets: [
        .target(name: "SCSITargetKit", dependencies: [.product(name: "EmulatorMedia", package: "EmulatorMedia")]),
        .testTarget(name: "SCSITargetKitTests", dependencies: ["SCSITargetKit"])
    ]
)
