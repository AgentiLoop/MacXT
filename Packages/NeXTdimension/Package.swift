// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeXTdimension",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeXTdimension", targets: ["NeXTdimension"])],
    dependencies: [.package(path: "../../../I860")],
    targets: [
        .target(name: "NeXTdimension", dependencies: [.product(name: "I860", package: "I860")]),
        .testTarget(name: "NeXTdimensionTests", dependencies: ["NeXTdimension"])
    ]
)
