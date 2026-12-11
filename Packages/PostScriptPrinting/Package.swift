// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "PostScriptPrinting",
    platforms: [.macOS(.v14)],
    products: [.library(name: "PostScriptPrinting", targets: ["PostScriptPrinting"])],
    dependencies: [.package(path: "../UserModeNetwork")],
    targets: [
        .target(name: "PostScriptPrinting", dependencies: [.product(name: "UserModeNetwork", package: "UserModeNetwork")]),
        .testTarget(name: "PostScriptPrintingTests", dependencies: ["PostScriptPrinting"])
    ]
)
