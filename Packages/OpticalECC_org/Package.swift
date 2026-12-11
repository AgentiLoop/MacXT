// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpticalECC",
    products: [.library(name: "OpticalECC", targets: ["OpticalECC"])],
    targets: [
        .target(name: "OpticalECC"),
        .testTarget(name: "OpticalECCTests", dependencies: ["OpticalECC"])
    ]
)
