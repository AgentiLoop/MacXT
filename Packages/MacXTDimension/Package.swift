// swift-tools-version: 6.0
// MacXTDimension: The NeXTdimension NextBus board.
// Each module keeps its own folder (sources, tests, CLEANROOM_SPEC.md, NOTICE.md, LICENSE,
// provenance) and stays a separate target and library product, so it can be moved to another
// parent or split back out by moving its folder and its entries here. See README.md.
import PackageDescription

let package = Package(
    name: "MacXTDimension",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "NeXTdimension", targets: ["NeXTdimension"])
    ],
    dependencies: [
        .package(path: "../../../i860Xp"),
        .package(path: "../MacXTChips"),
        .package(path: "../MacXTHost")
    ],
    targets: [
        .target(name: "NeXTdimension", dependencies: [.product(name: "i860Xp", package: "i860Xp"), .product(name: "Bt463RAMDAC", package: "MacXTChips"), .product(name: "GuestScreen", package: "MacXTHost")], path: "NeXTdimension/Sources/NeXTdimension"),
        .testTarget(name: "NeXTdimensionTests", dependencies: ["NeXTdimension", .product(name: "GuestScreen", package: "MacXTHost")], path: "NeXTdimension/Tests/NeXTdimensionTests")
    ]
)
