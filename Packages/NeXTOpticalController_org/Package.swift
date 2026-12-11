// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeXTOpticalController",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeXTOpticalController", targets: ["NeXTOpticalController"])],
    dependencies: [.package(path: "../OpticalECC")],
    targets: [
        .target(name: "NeXTOpticalController", dependencies: [.product(name: "OpticalECC", package: "OpticalECC")]),
        .testTarget(name: "NeXTOpticalControllerTests", dependencies: ["NeXTOpticalController"])
    ]
)
