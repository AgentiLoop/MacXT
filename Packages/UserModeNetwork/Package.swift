// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "UserModeNetwork",
    platforms: [.macOS(.v14)],
    products: [.library(name: "UserModeNetwork", targets: ["UserModeNetwork"])],
    dependencies: [.package(path: "../MB8795Ethernet")],
    targets: [
        .target(name: "UserModeNetwork", dependencies: [.product(name: "MB8795Ethernet", package: "MB8795Ethernet")]),
        .testTarget(name: "UserModeNetworkTests", dependencies: ["UserModeNetwork"])
    ]
)
