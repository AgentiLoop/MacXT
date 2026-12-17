// swift-tools-version: 6.0
// MacXTChips: Standard (non-NeXT) chips and the SCSI target layer, each usable on its own.
// Each module keeps its own folder (sources, tests, CLEANROOM_SPEC.md, NOTICE.md, LICENSE,
// provenance) and stays a separate target and library product, so it can be moved to another
// parent or split back out by moving its folder and its entries here. See README.md.
import PackageDescription

let package = Package(
    name: "MacXTChips",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "OpticalECC", targets: ["OpticalECC"]),
        .library(name: "Z8530", targets: ["Z8530"]),
        .library(name: "MC68HC68T1Clock", targets: ["MC68HC68T1Clock"]),
        .library(name: "Intel82077", targets: ["Intel82077"]),
        .library(name: "NCR53C90SCSI", targets: ["NCR53C90SCSI"]),
        .library(name: "SCSITargetKit", targets: ["SCSITargetKit"]),
        .library(name: "MB8795Ethernet", targets: ["MB8795Ethernet"]),
        .library(name: "Bt463RAMDAC", targets: ["Bt463RAMDAC"])
    ],
    dependencies: [
        .package(path: "../MacXTHost")
    ],
    targets: [
        .target(name: "OpticalECC", dependencies: [], path: "OpticalECC/Sources/OpticalECC"),
        .testTarget(name: "OpticalECCTests", dependencies: ["OpticalECC"], path: "OpticalECC/Tests/OpticalECCTests"),
        .target(name: "Z8530", dependencies: [], path: "Serial/Sources/Z8530"),
        .testTarget(name: "Z8530Tests", dependencies: ["Z8530"], path: "Serial/Tests/Z8530Tests"),
        .target(name: "MC68HC68T1Clock", dependencies: [], path: "Clock/Sources/MC68HC68T1Clock"),
        .testTarget(name: "MC68HC68T1ClockTests", dependencies: ["MC68HC68T1Clock"], path: "Clock/Tests/MC68HC68T1ClockTests"),
        .target(name: "Intel82077", dependencies: [.product(name: "EmulatorMedia", package: "MacXTHost")], path: "Floppy/Sources/Intel82077"),
        .testTarget(name: "Intel82077Tests", dependencies: ["Intel82077"], path: "Floppy/Tests/Intel82077Tests"),
        .target(name: "NCR53C90SCSI", dependencies: ["SCSITargetKit"], path: "SCSI/Sources/NCR53C90SCSI"),
        .testTarget(name: "NCR53C90SCSITests", dependencies: ["NCR53C90SCSI"], path: "SCSI/Tests/NCR53C90SCSITests"),
        .target(name: "SCSITargetKit", dependencies: [.product(name: "EmulatorMedia", package: "MacXTHost")], path: "Storage/Sources/SCSITargetKit"),
        .testTarget(name: "SCSITargetKitTests", dependencies: ["SCSITargetKit"], path: "Storage/Tests/SCSITargetKitTests"),
        .target(name: "MB8795Ethernet", dependencies: [], path: "Ethernet/Sources/MB8795Ethernet"),
        .testTarget(name: "MB8795EthernetTests", dependencies: ["MB8795Ethernet"], path: "Ethernet/Tests/MB8795EthernetTests"),
        .target(name: "Bt463RAMDAC", dependencies: [], path: "RAMDAC/Sources/Bt463RAMDAC"),
        .testTarget(name: "Bt463RAMDACTests", dependencies: ["Bt463RAMDAC"], path: "RAMDAC/Tests/Bt463RAMDACTests")
    ]
)
