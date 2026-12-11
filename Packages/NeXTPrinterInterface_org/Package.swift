// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "NeXTPrinterInterface",
    platforms: [.macOS(.v14)],
    products: [.library(name: "NeXTPrinterInterface", targets: ["NeXTPrinterInterface"])],
    targets: [
        .target(name: "NeXTPrinterInterface"),
        .testTarget(name: "NeXTPrinterInterfaceTests", dependencies: ["NeXTPrinterInterface"])
    ]
)
