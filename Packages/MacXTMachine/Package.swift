// swift-tools-version: 6.0
// MacXTMachine: the emulated NeXT machine itself — the 68040 on its bus, the board's registers
// and devices, device time, and the run loop. One target on purpose: everything an emulated
// instruction or device access touches is compiled together (see README.md).
import PackageDescription

let package = Package(
    name: "MacXTMachine",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MacXTMachine", targets: ["MacXTMachine"])],
    dependencies: [
        .package(url: "https://github.com/AgentiLoop/MacXTHost.git", revision: "f95149a862475b8bea1664fb6bafc3e6b42b4b70"),
        .package(url: "https://github.com/AgentiLoop/MacXTChips.git", revision: "fbeb829d8a9b5fd1697080293f1785f07a25deb6"),
        .package(url: "https://github.com/AgentiLoop/MacXTBoard.git", revision: "59c40f8f0afc6351bdfc952bdaced6a3d50676a9"),
        .package(url: "https://github.com/AgentiLoop/MacXTDimension.git", revision: "e0daefe8b0233c008cc1e6a58e92da1d2f557a57"),
        .package(url: "https://github.com/AgentiLoop/MacXTPlus.git", revision: "ad0de8eaf0ae44659d1802f0acf93f836f827cdd"),
        .package(path: "../../../M68K")
    ],
    targets: [
        .target(name: "MacXTMachine", dependencies: [
            .product(name: "M68K", package: "M68K"),
            .product(name: "EmulatorAudio", package: "MacXTHost"),
            .product(name: "EmulatorMedia", package: "MacXTHost"),
            .product(name: "GuestScreen", package: "MacXTHost"),
            .product(name: "Bt463RAMDAC", package: "MacXTChips"),
            .product(name: "Intel82077", package: "MacXTChips"),
            .product(name: "MB8795Ethernet", package: "MacXTChips"),
            .product(name: "MC68HC68T1Clock", package: "MacXTChips"),
            .product(name: "NCR53C90SCSI", package: "MacXTChips"),
            .product(name: "SCSITargetKit", package: "MacXTChips"),
            .product(name: "NeXTADB", package: "MacXTBoard"),
            .product(name: "NeXTBoardFacts", package: "MacXTBoard"),
            .product(name: "NeXTDMA", package: "MacXTBoard"),
            .product(name: "NeXTDSP", package: "MacXTBoard"),
            .product(name: "NeXTHardclock", package: "MacXTBoard"),
            .product(name: "NeXTInterfaceChip", package: "MacXTBoard"),
            .product(name: "NeXTKMS", package: "MacXTBoard"),
            .product(name: "NeXTOpticalController", package: "MacXTBoard"),
            .product(name: "NeXTPrinterInterface", package: "MacXTBoard"),
            .product(name: "NeXTSerial", package: "MacXTBoard"),
            .product(name: "NeXTTurboMemoryController", package: "MacXTBoard"),
            .product(name: "NeXTcube", package: "MacXTBoard"),
            .product(name: "NeXTstation", package: "MacXTBoard"),
            .product(name: "NeXTdimension", package: "MacXTDimension"),
            .product(name: "GuestPatches", package: "MacXTPlus"),
            .product(name: "PVBlock", package: "MacXTPlus")
        ],
        // The emulation loop touches the machine's stored properties every instruction;
        // run-time exclusivity checks there cost about 10% of emulation speed.
        swiftSettings: [.unsafeFlags(["-enforce-exclusivity=unchecked"])]),
        .testTarget(name: "MacXTMachineTests", dependencies: [
            "MacXTMachine",
            .product(name: "GuestScreen", package: "MacXTHost"),
            .product(name: "Intel82077", package: "MacXTChips"),
            .product(name: "SCSITargetKit", package: "MacXTChips"),
            .product(name: "NeXTBoardFacts", package: "MacXTBoard"),
            .product(name: "NeXTcube", package: "MacXTBoard"),
            .product(name: "NeXTstation", package: "MacXTBoard")
        ])
    ]
)
