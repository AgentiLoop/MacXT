// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacXT",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacXT", targets: ["MacXT"])],
    dependencies: [
        .package(url: "https://github.com/AgentiLoop/M68K.git", from: "1.3.2"),
        .package(url: "https://github.com/AgentiLoop/I860.git", from: "1.0.1")
    ],
    targets: [
        .executableTarget(name: "MacXT", dependencies: [
            .product(name: "M68K", package: "M68K"), .product(name: "I860", package: "I860")
        ]),
        .testTarget(name: "MacXTTests", dependencies: ["MacXT"])
    ]
)
