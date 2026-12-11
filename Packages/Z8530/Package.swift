// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Z8530",
    products: [.library(name: "Z8530", targets: ["Z8530"])],
    targets: [
        .target(name: "Z8530"),
        .testTarget(name: "Z8530Tests", dependencies: ["Z8530"])
    ]
)
