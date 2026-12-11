// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MB8795Ethernet",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MB8795Ethernet", targets: ["MB8795Ethernet"])],
    dependencies: [],
    targets: [
        .target(name: "MB8795Ethernet", dependencies: []),
        .testTarget(name: "MB8795EthernetTests", dependencies: ["MB8795Ethernet"])
    ]
)
