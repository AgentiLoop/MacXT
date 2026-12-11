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
        .library(name: "Z8530", targets: ["Z8530"]),
        .library(name: "MC68HC68T1", targets: ["MC68HC68T1"]),
        .library(name: "Intel82077", targets: ["Intel82077"]),
        .library(name: "NCR53C90", targets: ["NCR53C90"]),
        .library(name: "SCSITargetKit", targets: ["SCSITargetKit"]),
        .library(name: "MB8795Ethernet", targets: ["MB8795Ethernet"]),
        .library(name: "Bt463RAMDAC", targets: ["Bt463RAMDAC"]),
        .library(name: "OpticalECC", targets: ["OpticalECC"])
    ],
    dependencies: [
        .package(path: "../MacXTHost")
    ],
    targets: [
        .target(name: "Z8530", dependencies: [], path: "Z8530/Sources/Z8530"),
        .testTarget(name: "Z8530Tests", dependencies: ["Z8530"], path: "Z8530/Tests/Z8530Tests"),
        .target(name: "MC68HC68T1", dependencies: [], path: "MC68HC68T1/Sources/MC68HC68T1"),
        .testTarget(name: "MC68HC68T1Tests", dependencies: ["MC68HC68T1"], path: "MC68HC68T1/Tests/MC68HC68T1Tests"),
        .target(name: "Intel82077", dependencies: [.product(name: "EmulatorMedia", package: "MacXTHost")], path: "Intel82077/Sources/Intel82077"),
        .testTarget(name: "Intel82077Tests", dependencies: ["Intel82077"], path: "Intel82077/Tests/Intel82077Tests"),
        .target(name: "NCR53C90", dependencies: ["SCSITargetKit"], path: "NCR53C90/Sources/NCR53C90"),
        .testTarget(name: "NCR53C90Tests", dependencies: ["NCR53C90"], path: "NCR53C90/Tests/NCR53C90Tests"),
        .target(name: "SCSITargetKit", dependencies: [.product(name: "EmulatorMedia", package: "MacXTHost")], path: "SCSITargetKit/Sources/SCSITargetKit"),
        .testTarget(name: "SCSITargetKitTests", dependencies: ["SCSITargetKit"], path: "SCSITargetKit/Tests/SCSITargetKitTests"),
        .target(name: "MB8795Ethernet", dependencies: [], path: "MB8795Ethernet/Sources/MB8795Ethernet"),
        .testTarget(name: "MB8795EthernetTests", dependencies: ["MB8795Ethernet"], path: "MB8795Ethernet/Tests/MB8795EthernetTests"),
        .target(name: "Bt463RAMDAC", dependencies: [], path: "Bt463RAMDAC/Sources/Bt463RAMDAC"),
        .testTarget(name: "Bt463RAMDACTests", dependencies: ["Bt463RAMDAC"], path: "Bt463RAMDAC/Tests/Bt463RAMDACTests"),
        .target(name: "OpticalECC", dependencies: [], path: "OpticalECC/Sources/OpticalECC"),
        .testTarget(name: "OpticalECCTests", dependencies: ["OpticalECC"], path: "OpticalECC/Tests/OpticalECCTests")
    ]
)
