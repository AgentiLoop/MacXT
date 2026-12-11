// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeXTDMA",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeXTDMA", targets: ["NeXTDMA"])],
    dependencies: [
        .package(path: "../NeXTOpticalController"),
        .package(path: "../Intel82077"),
        .package(path: "../MB8795Ethernet"),
        .package(path: "../NeXTKMS")
    ],
    targets: [
        .target(name: "NeXTDMA", dependencies: [
            .product(name: "NeXTOpticalController", package: "NeXTOpticalController"),
            .product(name: "Intel82077", package: "Intel82077"),
            .product(name: "MB8795Ethernet", package: "MB8795Ethernet"),
            .product(name: "NeXTKMS", package: "NeXTKMS")
        ]),
        .testTarget(name: "NeXTDMATests", dependencies: ["NeXTDMA"])
    ]
)
