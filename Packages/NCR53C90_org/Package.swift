// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NCR53C90",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NCR53C90", targets: ["NCR53C90"])],
    dependencies: [.package(path: "../SCSITargetKit")],
    targets: [
        .target(name: "NCR53C90", dependencies: [.product(name: "SCSITargetKit", package: "SCSITargetKit")]),
        .testTarget(name: "NCR53C90Tests", dependencies: ["NCR53C90"])
    ]
)
