// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacXTCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MacXTCore", targets: ["MacXTCore"])],
    dependencies: [
        .package(path: "../MacXTHost"),
        .package(path: "../MacXTChips"),
        .package(path: "../MacXTBoard"),
        .package(path: "../MacXTDimension"),
        .package(path: "../MacXTServices"),
        .package(path: "../MacXTPlus"),
        .package(path: "../../../M68K"),
        .package(path: "../../../I860")
    ],
    targets: [
        .target(name: "MacXTCore", dependencies: [
            .product(name: "EmulatorDisplay", package: "MacXTHost"),
            .product(name: "GuestScreen", package: "MacXTHost"),
            .product(name: "NeXTKMS", package: "MacXTBoard"),
            .product(name: "EmulatorAudio", package: "MacXTHost"),
            .product(name: "M68K", package: "M68K"),
            .product(name: "I860", package: "I860"),
            .product(name: "MC68HC68T1Clock", package: "MacXTChips"),
            .product(name: "EmulatorMedia", package: "MacXTHost"),
            .product(name: "EmulatorMediaHost", package: "MacXTHost"),
            .product(name: "Intel82077", package: "MacXTChips"),
            .product(name: "SCSITargetKit", package: "MacXTChips"),
            .product(name: "NCR53C90SCSI", package: "MacXTChips"),
            .product(name: "MB8795Ethernet", package: "MacXTChips"),
            .product(name: "UserModeNetwork", package: "MacXTServices"),
            .product(name: "GuestBrowserHost", package: "MacXTPlus"),
            .product(name: "PostScriptPrinting", package: "MacXTPlus"),
            .product(name: "SystemInfoHost", package: "MacXTPlus"),
            .product(name: "GuestPatches", package: "MacXTPlus"),
            .product(name: "N10Clock", package: "MacXTPlus"),
            .product(name: "StartupDisk", package: "MacXTPlus"),
            .product(name: "NVStore", package: "MacXTPlus"),
            .product(name: "LANBridge", package: "MacXTPlus"),
            .product(name: "PVBlock", package: "MacXTPlus"),
            .product(name: "NeXTHardclock", package: "MacXTBoard"),
            .product(name: "NeXTADB", package: "MacXTBoard"),
            .product(name: "NeXTPrinterInterface", package: "MacXTBoard"),
            .product(name: "NeXTTurboMemoryController", package: "MacXTBoard"),
            .product(name: "Bt463RAMDAC", package: "MacXTChips"),
            .product(name: "NeXTOpticalController", package: "MacXTBoard"),
            .product(name: "NeXTDMA", package: "MacXTBoard"),
            .product(name: "NeXTInterfaceChip", package: "MacXTBoard"),
            .product(name: "NeXTSerial", package: "MacXTBoard"),
            .product(name: "NeXTDSP", package: "MacXTBoard"),
            .product(name: "NeXTdimension", package: "MacXTDimension")
        ],
        // The emulation loop touches the machine's stored properties every instruction;
        // run-time exclusivity checks there cost about 10% of emulation speed.
        swiftSettings: [.unsafeFlags(["-enforce-exclusivity=unchecked"])]),
        .testTarget(name: "MacXTCoreTests", dependencies: ["MacXTCore", .product(name: "Intel82077", package: "MacXTChips")])
    ]
)
