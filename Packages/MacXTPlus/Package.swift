// swift-tools-version: 6.0
// MacXTPlus: MacXT's own additions — guest PostScript printing, a folder
// of the Mac's the guest finds by itself (SharedFolder), one clipboard for both
// (SharedClipboard), the guest
// WebBrowser's Mac side, System Info, the guest patches (1920 x 1080 ROM and kernel, the
// graphical-boot string table fix, the PV SSD kernel, the board speed the kernel reports), the
// PV disk itself (PVBlock), the i860 XP clock (N11Clock) and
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
    dependencies: [
        .package(url: "https://github.com/AgentiLoop/MacXTServices.git", revision: "6405dbf455c804f48f4340b57441d7aab8512552"),
        .package(path: "../../../MacXTChips"),
        .package(path: "../../../MacXTDimension"),
        .package(path: "../../../i860Xp")
    ],
    targets: [
        .target(name: "GuestBrowserHost", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "GuestBrowserHost/Sources/GuestBrowserHost"),
        .testTarget(name: "GuestBrowserHostTests", dependencies: ["GuestBrowserHost"], path: "GuestBrowserHost/Tests/GuestBrowserHostTests"),
        .target(name: "PostScriptPrinting", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "PostScriptPrinting/Sources/PostScriptPrinting"),
        .testTarget(name: "PostScriptPrintingTests", dependencies: ["PostScriptPrinting"], path: "PostScriptPrinting/Tests/PostScriptPrintingTests"),
        .target(name: "SharedClipboard", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "SharedClipboard/Sources/SharedClipboard"),
        .testTarget(name: "SharedClipboardTests", dependencies: ["SharedClipboard", .product(name: "UserModeNetwork", package: "MacXTServices")], path: "SharedClipboard/Tests/SharedClipboardTests"),
        .target(name: "SharedFolder", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "SharedFolder/Sources/SharedFolder"),
        .testTarget(name: "SharedFolderTests", dependencies: ["SharedFolder", .product(name: "UserModeNetwork", package: "MacXTServices")], path: "SharedFolder/Tests/SharedFolderTests"),
        .target(name: "SystemInfoHost", dependencies: [.product(name: "UserModeNetwork", package: "MacXTServices")], path: "SystemInfoHost/Sources/SystemInfoHost"),
        .testTarget(name: "SystemInfoHostTests", dependencies: ["SystemInfoHost"], path: "SystemInfoHost/Tests/SystemInfoHostTests"),
        .target(name: "GuestPatches", path: "GuestPatches/Sources/GuestPatches"),
        .testTarget(name: "GuestPatchesTests", dependencies: ["GuestPatches"], path: "GuestPatches/Tests/GuestPatchesTests"),
        .target(name: "N11Clock", dependencies: [.product(name: "i860Xp", package: "i860Xp"), .product(name: "NeXTdimension", package: "MacXTDimension")], path: "N11Clock/Sources/N11Clock"),
        .testTarget(name: "N11ClockTests", dependencies: ["N11Clock"], path: "N11Clock/Tests/N11ClockTests"),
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
