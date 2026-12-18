// swift-tools-version: 6.0
// MacXTPlus: what MacXT has that Previous does not — guest PostScript printing, the guest
// WebBrowser's Mac side, System Info, the guest patches (1920 x 1080 ROM and kernel, the
// graphical-boot string table fix, the PV SSD kernel, the board speed the kernel reports), the
// PV disk itself (PVBlock), the i860 XR/XP clock (N10Clock) and
// the startup disk choice: HD, SSD via its bootstrap, CD-ROM image or floppy (StartupDisk),
// NVRAM kept in a file (NVStore) and Ethernet bridged onto a Mac interface (LANBridge).
// Each module keeps its own folder and stays a separate target and library product, so it
// can be moved or split out. See README.md.
import PackageDescription

let package = Package(
    name: "MacXTPlus",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "GuestBrowserHost", targets: ["GuestBrowserHost"]),
        .library(name: "PostScriptPrinting", targets: ["PostScriptPrinting"]),
        .library(name: "SystemInfoHost", targets: ["SystemInfoHost"]),
        .library(name: "GuestPatches", targets: ["GuestPatches"]),
        .library(name: "N10Clock", targets: ["N10Clock"]),
        .library(name: "StartupDisk", targets: ["StartupDisk"]),
        .library(name: "NVStore", targets: ["NVStore"]),
        .library(name: "LANBridge", targets: ["LANBridge"]),
        .library(name: "PVBlock", targets: ["PVBlock"])
    ],
    dependencies: [
        .package(path: "../MacXTServices"),
        .package(path: "../MacXTChips"),
        .package(path: "../MacXTDimension"),
        .package(path: "../../../I860")
    ],
    targets: [
        .target(name: "GuestBrowserHost", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "GuestBrowserHost/Sources/GuestBrowserHost"),
        .testTarget(name: "GuestBrowserHostTests", dependencies: ["GuestBrowserHost"], path: "GuestBrowserHost/Tests/GuestBrowserHostTests"),
        .target(name: "PostScriptPrinting", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "PostScriptPrinting/Sources/PostScriptPrinting"),
        .testTarget(name: "PostScriptPrintingTests", dependencies: ["PostScriptPrinting"], path: "PostScriptPrinting/Tests/PostScriptPrintingTests"),
        .target(name: "SystemInfoHost", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "SystemInfoHost/Sources/SystemInfoHost"),
        .testTarget(name: "SystemInfoHostTests", dependencies: ["SystemInfoHost"], path: "SystemInfoHost/Tests/SystemInfoHostTests"),
        .target(name: "GuestPatches", path: "GuestPatches/Sources/GuestPatches"),
        .testTarget(name: "GuestPatchesTests", dependencies: ["GuestPatches"], path: "GuestPatches/Tests/GuestPatchesTests"),
        .target(name: "N10Clock", dependencies: [.product(name: "I860", package: "I860"), .product(name: "NeXTdimension", package: "MacXTDimension")], path: "N10Clock/Sources/N10Clock"),
        .testTarget(name: "N10ClockTests", dependencies: ["N10Clock"], path: "N10Clock/Tests/N10ClockTests"),
        .target(name: "StartupDisk", path: "StartupDisk/Sources/StartupDisk"),
        .testTarget(name: "StartupDiskTests", dependencies: ["StartupDisk"], path: "StartupDisk/Tests/StartupDiskTests"),
        .target(name: "NVStore", path: "NVStore/Sources/NVStore"),
        .testTarget(name: "NVStoreTests", dependencies: ["NVStore"], path: "NVStore/Tests/NVStoreTests"),
        .target(name: "LANBridge", dependencies: [.product(name: "MB8795Ethernet", package: "MacXTChips")], path: "LANBridge/Sources/LANBridge"),
        .testTarget(name: "LANBridgeTests", dependencies: ["LANBridge"], path: "LANBridge/Tests/LANBridgeTests"),
        .target(name: "PVBlock", path: "PVBlock/Sources/PVBlock"),
        .testTarget(name: "PVBlockTests", dependencies: ["PVBlock"], path: "PVBlock/Tests/PVBlockTests")
    ]
)
