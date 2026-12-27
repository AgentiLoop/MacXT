// swift-tools-version: 6.0
// MacXTCore: the MacXT app around the machine (MacXTMachine) — the emulation thread, the
// session and its setup, the window, menus and display, the windowless runner and the disk
// tools. The machine itself is ../MacXTMachine.
import PackageDescription

let package = Package(
    name: "MacXTCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MacXTCore", targets: ["MacXTCore"])],
    dependencies: [
        .package(path: "../MacXTMachine"),
        .package(path: "../../../MacXTHost"),
        .package(path: "../../../MacXTBoard"),
        .package(path: "../../../MacXTChips"),
        .package(path: "../../../MacXTDimension"),
        .package(url: "https://github.com/AgentiLoop/MacXTServices.git", revision: "6405dbf455c804f48f4340b57441d7aab8512552"),
        .package(url: "https://github.com/AgentiLoop/MacXTPlus.git", revision: "ad0de8eaf0ae44659d1802f0acf93f836f827cdd"),
        .package(path: "../../../M68K"),
        .package(path: "../../../i860Xp")
    ],
    targets: [
        .target(name: "MacXTCore", dependencies: [
            .product(name: "MacXTMachine", package: "MacXTMachine"),
            .product(name: "M68K", package: "M68K"),
            .product(name: "i860Xp", package: "i860Xp"),
            .product(name: "EmulatorAudio", package: "MacXTHost"),
            .product(name: "EmulatorDisplay", package: "MacXTHost"),
            .product(name: "EmulatorMedia", package: "MacXTHost"),
            .product(name: "EmulatorMediaHost", package: "MacXTHost"),
            .product(name: "GuestScreen", package: "MacXTHost"),
            .product(name: "Intel82077", package: "MacXTChips"),
            .product(name: "NeXTOpticalController", package: "MacXTBoard"),
            .product(name: "MB8795Ethernet", package: "MacXTChips"),
            .product(name: "MC68HC68T1Clock", package: "MacXTChips"),
            .product(name: "SCSITargetKit", package: "MacXTChips"),
            .product(name: "NeXTdimension", package: "MacXTDimension"),
            .product(name: "UserModeNetwork", package: "MacXTServices"),
            .product(name: "GuestBrowserHost", package: "MacXTPlus"),
            .product(name: "GuestPatches", package: "MacXTPlus"),
            .product(name: "LANBridge", package: "MacXTPlus"),
            .product(name: "N11Clock", package: "MacXTPlus"),
            .product(name: "NVStore", package: "MacXTPlus"),
            .product(name: "PVBlock", package: "MacXTPlus"),
            .product(name: "PostScriptPrinting", package: "MacXTPlus"),
            .product(name: "SharedClipboard", package: "MacXTPlus"),
            .product(name: "SharedFolder", package: "MacXTPlus"),
            .product(name: "StartupDisk", package: "MacXTPlus"),
            .product(name: "SystemInfoHost", package: "MacXTPlus")
        ]),
        .testTarget(name: "MacXTCoreTests", dependencies: [
            "MacXTCore",
            .product(name: "EmulatorDisplay", package: "MacXTHost")
        ])
    ]
)
