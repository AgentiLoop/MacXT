// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacXT",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacXT", targets: ["MacXT"])],
    dependencies: [.package(path: "../M68K")],
    targets: [
        .executableTarget(name: "MacXT", dependencies: [.product(name: "M68K", package: "M68K")]),
        .testTarget(name: "MacXTTests", dependencies: ["MacXT"])
    ]
)
