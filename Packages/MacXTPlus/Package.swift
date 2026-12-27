// swift-tools-version: 6.0
// MacXTPlus keeps its additions independent; MacXTCore owns cross-package integration.
import PackageDescription

let package = Package(
    name: "MacXTPlus",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GuestBrowserHost", targets: ["GuestBrowserHost"]),
        .library(name: "PostScriptPrinting", targets: ["PostScriptPrinting"]),
        .library(name: "SharedClipboard", targets: ["SharedClipboard"]),
        .library(name: "SharedFolder", targets: ["SharedFolder"]),
        .library(name: "SystemInfoHost", targets: ["SystemInfoHost"]),
        .library(name: "GuestPatches", targets: ["GuestPatches"]),
        .library(name: "N11Clock", targets: ["N11Clock"]),
        .library(name: "StartupDisk", targets: ["StartupDisk"]),
        .library(name: "NVStore", targets: ["NVStore"]),
        .library(name: "LANBridge", targets: ["LANBridge"]),
        .library(name: "PVBlock", targets: ["PVBlock"])
    ],
    dependencies: [],
    targets: [
        .target(name: "GuestBrowserHost", path: "GuestBrowserHost/Sources/GuestBrowserHost"),
        .testTarget(name: "GuestBrowserHostTests", dependencies: ["GuestBrowserHost"], path: "GuestBrowserHost/Tests/GuestBrowserHostTests"),
        .target(name: "PostScriptPrinting", path: "PostScriptPrinting/Sources/PostScriptPrinting"),
        .testTarget(name: "PostScriptPrintingTests", dependencies: ["PostScriptPrinting"], path: "PostScriptPrinting/Tests/PostScriptPrintingTests"),
        .target(name: "SharedClipboard", path: "SharedClipboard/Sources/SharedClipboard"),
        .testTarget(name: "SharedClipboardTests", dependencies: ["SharedClipboard"], path: "SharedClipboard/Tests/SharedClipboardTests"),
        .target(name: "SharedFolder", path: "SharedFolder/Sources/SharedFolder"),
        .testTarget(name: "SharedFolderTests", dependencies: ["SharedFolder"], path: "SharedFolder/Tests/SharedFolderTests"),
        .target(name: "SystemInfoHost", path: "SystemInfoHost/Sources/SystemInfoHost"),
        .testTarget(name: "SystemInfoHostTests", dependencies: ["SystemInfoHost"], path: "SystemInfoHost/Tests/SystemInfoHostTests"),
        .target(name: "GuestPatches", path: "GuestPatches/Sources/GuestPatches"),
        .testTarget(name: "GuestPatchesTests", dependencies: ["GuestPatches"], path: "GuestPatches/Tests/GuestPatchesTests"),
        .target(name: "N11Clock", path: "N11Clock/Sources/N11Clock"),
        .testTarget(name: "N11ClockTests", dependencies: ["N11Clock"], path: "N11Clock/Tests/N11ClockTests"),
        .target(name: "StartupDisk", path: "StartupDisk/Sources/StartupDisk"),
        .testTarget(name: "StartupDiskTests", dependencies: ["StartupDisk"], path: "StartupDisk/Tests/StartupDiskTests"),
        .target(name: "NVStore", path: "NVStore/Sources/NVStore"),
        .testTarget(name: "NVStoreTests", dependencies: ["NVStore"], path: "NVStore/Tests/NVStoreTests"),
        .target(name: "LANBridge", path: "LANBridge/Sources/LANBridge"),
        .testTarget(name: "LANBridgeTests", dependencies: ["LANBridge"], path: "LANBridge/Tests/LANBridgeTests"),
        .target(name: "PVBlock", path: "PVBlock/Sources/PVBlock"),
        .testTarget(name: "PVBlockTests", dependencies: ["PVBlock"], path: "PVBlock/Tests/PVBlockTests")
    ]
)
