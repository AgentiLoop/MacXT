// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Intel82077",
    platforms: [.macOS(.v14)],
    products: [.library(name: "Intel82077", targets: ["Intel82077"])],
    dependencies: [.package(path: "../EmulatorMedia")],
    targets: [
        .target(name: "Intel82077", dependencies: [.product(name: "EmulatorMedia", package: "EmulatorMedia")]),
        .testTarget(name: "Intel82077Tests", dependencies: ["Intel82077"])
    ]
)
