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
        .package(url: "https://github.com/AgentiLoop/MacXTMachine.git", revision: "107295f2c44a6b1178b8b0fa62c093f9c0a3d1bf"),
        .package(url: "https://github.com/AgentiLoop/MacXTHost.git", revision: "f95149a862475b8bea1664fb6bafc3e6b42b4b70"),
        .package(url: "https://github.com/AgentiLoop/MacXTBoard.git", revision: "59c40f8f0afc6351bdfc952bdaced6a3d50676a9"),
        .package(url: "https://github.com/AgentiLoop/MacXTChips.git", revision: "fbeb829d8a9b5fd1697080293f1785f07a25deb6"),
        .package(url: "https://github.com/AgentiLoop/MacXTDimension.git", revision: "e0daefe8b0233c008cc1e6a58e92da1d2f557a57"),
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
