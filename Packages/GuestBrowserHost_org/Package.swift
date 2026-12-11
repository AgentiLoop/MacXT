// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GuestBrowserHost",
    platforms: [.macOS(.v14)],
    products: [.library(name: "GuestBrowserHost", targets: ["GuestBrowserHost"])],
    dependencies: [.package(path: "../UserModeNetwork")],
    targets: [
        .target(name: "GuestBrowserHost", dependencies: [.product(name: "UserModeNetwork", package: "UserModeNetwork")]),
        .testTarget(name: "GuestBrowserHostTests", dependencies: ["GuestBrowserHost"])
    ]
)
