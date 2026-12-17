// swift-tools-version: 6.0
// MacXTPlus: what MacXT has that Previous does not — guest PostScript printing, the guest
// WebBrowser's Mac side, System Info, and the guest patches (1920 x 1080 ROM and kernel,
// the graphical-boot string table fix, the PV SSD kernel). Each module keeps its own folder and stays a separate
// target and library product, so it can be moved or split out. See README.md.
import PackageDescription

let package = Package(
    name: "MacXTPlus",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GuestBrowserHost", targets: ["GuestBrowserHost"]),
        .library(name: "PostScriptPrinting", targets: ["PostScriptPrinting"]),
        .library(name: "SystemInfoHost", targets: ["SystemInfoHost"]),
        .library(name: "GuestPatches", targets: ["GuestPatches"])
    ],
    dependencies: [
        .package(path: "../MacXTServices")
    ],
    targets: [
        .target(name: "GuestBrowserHost", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "GuestBrowserHost/Sources/GuestBrowserHost"),
        .testTarget(name: "GuestBrowserHostTests", dependencies: ["GuestBrowserHost"], path: "GuestBrowserHost/Tests/GuestBrowserHostTests"),
        .target(name: "PostScriptPrinting", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "PostScriptPrinting/Sources/PostScriptPrinting"),
        .testTarget(name: "PostScriptPrintingTests", dependencies: ["PostScriptPrinting"], path: "PostScriptPrinting/Tests/PostScriptPrintingTests"),
        .target(name: "SystemInfoHost", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "SystemInfoHost/Sources/SystemInfoHost"),
        .testTarget(name: "SystemInfoHostTests", dependencies: ["SystemInfoHost"], path: "SystemInfoHost/Tests/SystemInfoHostTests"),
        .target(name: "GuestPatches", path: "GuestPatches/Sources/GuestPatches"),
        .testTarget(name: "GuestPatchesTests", dependencies: ["GuestPatches"], path: "GuestPatches/Tests/GuestPatchesTests")
    ]
)
