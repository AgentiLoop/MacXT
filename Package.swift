// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacXT",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacXT", targets: ["MacXT"])],
    dependencies: [
        .package(path: "../M68K"),
        .package(path: "../I860"),
        .package(path: "../DSP")
    ],
    targets: [
        .executableTarget(name: "MacXT", dependencies: [
            .product(name: "M68K", package: "M68K"),
            .product(name: "I860", package: "I860"),
            .product(name: "DSP", package: "DSP")
        ]),
        .testTarget(name: "MacXTTests", dependencies: ["MacXT"])
    ]
)
