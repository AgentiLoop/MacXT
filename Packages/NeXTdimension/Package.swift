// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeXTdimension",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeXTdimension", targets: ["NeXTdimension"])],
    dependencies: [.package(path: "../../../I860"), .package(path: "../Bt463RAMDAC")],
    targets: [
        .target(name: "NeXTdimension", dependencies: [.product(name: "I860", package: "I860"),
                                                    .product(name: "Bt463RAMDAC", package: "Bt463RAMDAC")]),
        .testTarget(name: "NeXTdimensionTests", dependencies: ["NeXTdimension"])
    ]
)
