// swift-tools-version: 6.0
// MacXTBoard: NeXT's own board logic: DMA, KMS, ADB, timers, printer, TMC, the NextBus
// interface chip, and the board's glue around its serial controller and its DSP.
// Each module keeps its own folder (sources, tests, CLEANROOM_SPEC.md, NOTICE.md, LICENSE,
// provenance) and stays a separate target and library product, so it can be moved to another
// parent or split back out by moving its folder and its entries here. See README.md.
import PackageDescription

let package = Package(
    name: "MacXTBoard",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "NeXTOpticalController", targets: ["NeXTOpticalController"]),
        .library(name: "NeXTDMA", targets: ["NeXTDMA"]),
        .library(name: "NeXTKMS", targets: ["NeXTKMS"]),
        .library(name: "NeXTADB", targets: ["NeXTADB"]),
        .library(name: "NeXTHardclock", targets: ["NeXTHardclock"]),
        .library(name: "NeXTPrinterInterface", targets: ["NeXTPrinterInterface"]),
        .library(name: "NeXTTurboMemoryController", targets: ["NeXTTurboMemoryController"]),
        .library(name: "NeXTInterfaceChip", targets: ["NeXTInterfaceChip"]),
        .library(name: "NeXTSerial", targets: ["NeXTSerial"]),
        .library(name: "NeXTDSP", targets: ["NeXTDSP"])
    ],
    dependencies: [
        .package(path: "../MacXTChips"),
        .package(path: "../MacXTHost"),
        .package(path: "../../../DSP")
    ],
    targets: [
        .target(name: "NeXTOpticalController", dependencies: [.product(name: "OpticalECC", package: "MacXTChips")], path: "NeXTOpticalController/Sources/NeXTOpticalController"),
        .testTarget(name: "NeXTOpticalControllerTests", dependencies: ["NeXTOpticalController"], path: "NeXTOpticalController/Tests/NeXTOpticalControllerTests"),
        .target(name: "NeXTDMA", dependencies: [.product(name: "Intel82077", package: "MacXTChips"), .product(name: "MB8795Ethernet", package: "MacXTChips"), "NeXTKMS", "NeXTOpticalController"], path: "NeXTDMA/Sources/NeXTDMA"),
        .testTarget(name: "NeXTDMATests", dependencies: ["NeXTDMA"], path: "NeXTDMA/Tests/NeXTDMATests"),
        .target(name: "NeXTKMS", dependencies: [.product(name: "EmulatorAudio", package: "MacXTHost")], path: "NeXTKMS/Sources/NeXTKMS"),
        .testTarget(name: "NeXTKMSTests", dependencies: ["NeXTKMS", .product(name: "EmulatorAudio", package: "MacXTHost")], path: "NeXTKMS/Tests/NeXTKMSTests"),
        .target(name: "NeXTADB", dependencies: [], path: "NeXTADB/Sources/NeXTADB"),
        .testTarget(name: "NeXTADBTests", dependencies: ["NeXTADB"], path: "NeXTADB/Tests/NeXTADBTests"),
        .target(name: "NeXTHardclock", dependencies: [], path: "NeXTHardclock/Sources/NeXTHardclock"),
        .testTarget(name: "NeXTHardclockTests", dependencies: ["NeXTHardclock"], path: "NeXTHardclock/Tests/NeXTHardclockTests"),
        .target(name: "NeXTPrinterInterface", dependencies: [], path: "NeXTPrinterInterface/Sources/NeXTPrinterInterface"),
        .testTarget(name: "NeXTPrinterInterfaceTests", dependencies: ["NeXTPrinterInterface"], path: "NeXTPrinterInterface/Tests/NeXTPrinterInterfaceTests"),
        .target(name: "NeXTTurboMemoryController", dependencies: [], path: "NeXTTurboMemoryController/Sources/NeXTTurboMemoryController"),
        .testTarget(name: "NeXTTurboMemoryControllerTests", dependencies: ["NeXTTurboMemoryController"], path: "NeXTTurboMemoryController/Tests/NeXTTurboMemoryControllerTests"),
        .target(name: "NeXTInterfaceChip", dependencies: [], path: "NeXTInterfaceChip/Sources/NeXTInterfaceChip"),
        .testTarget(name: "NeXTInterfaceChipTests", dependencies: ["NeXTInterfaceChip"], path: "NeXTInterfaceChip/Tests/NeXTInterfaceChipTests"),
        .target(name: "NeXTSerial", dependencies: [.product(name: "Z8530", package: "MacXTChips")], path: "NeXTSerial/Sources/NeXTSerial"),
        .testTarget(name: "NeXTSerialTests", dependencies: ["NeXTSerial"], path: "NeXTSerial/Tests/NeXTSerialTests"),
        .target(name: "NeXTDSP", dependencies: [.product(name: "DSP", package: "DSP"), .product(name: "EmulatorAudio", package: "MacXTHost"), "NeXTDMA"], path: "NeXTDSP/Sources/NeXTDSP"),
        .testTarget(name: "NeXTDSPTests", dependencies: ["NeXTDSP", "NeXTDMA", .product(name: "DSP", package: "DSP")], path: "NeXTDSP/Tests/NeXTDSPTests")
    ]
)
