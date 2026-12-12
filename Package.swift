// swift-tools-version: 6.0
import PackageDescription

// Flags for the release build only (APP_HARDENING.md): no local symbols in the symbol
// table, no debugging symbols.
let releaseOnly = BuildSettingCondition.when(configuration: .release)
let releaseHardening: [SwiftSetting] = [
    .unsafeFlags(["-Xlinker", "-x", "-Xlinker", "-S"], releaseOnly)
]

let package = Package(
    name: "MacXT",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacXT", targets: ["MacXT"])],
    dependencies: [
        .package(path: "Packages/MacXTHost"),
        .package(path: "Packages/MacXTChips"),
        .package(path: "Packages/MacXTBoard"),
        .package(path: "Packages/MacXTDimension"),
        .package(path: "Packages/MacXTServices"),
        .package(path: "../M68K"),
        .package(path: "../I860"),
        .package(path: "../DSP")
    ],
    targets: [
        .executableTarget(name: "MacXT", dependencies: [
            .product(name: "EmulatorDisplay", package: "MacXTHost"),
            .product(name: "NeXTKMS", package: "MacXTBoard"),
            .product(name: "OpticalECC", package: "MacXTChips"),
            .product(name: "Z8530", package: "MacXTChips"),
            .product(name: "EmulatorAudio", package: "MacXTHost"),
            .product(name: "M68K", package: "M68K"),
            .product(name: "I860", package: "I860"),
            .product(name: "DSP", package: "DSP"),
            .product(name: "MC68HC68T1Clock", package: "MacXTChips"),
            .product(name: "EmulatorMedia", package: "MacXTHost"),
            .product(name: "EmulatorMediaHost", package: "MacXTHost"),
            .product(name: "Intel82077", package: "MacXTChips"),
            .product(name: "SCSITargetKit", package: "MacXTChips"),
            .product(name: "NCR53C90SCSI", package: "MacXTChips"),
            .product(name: "MB8795Ethernet", package: "MacXTChips"),
            .product(name: "UserModeNetwork", package: "MacXTServices"),
            .product(name: "GuestBrowserHost", package: "MacXTServices"),
            .product(name: "PostScriptPrinting", package: "MacXTServices"),
            .product(name: "NeXTHardclock", package: "MacXTBoard"),
            .product(name: "NeXTADB", package: "MacXTBoard"),
            .product(name: "NeXTPrinterInterface", package: "MacXTBoard"),
            .product(name: "NeXTTurboMemoryController", package: "MacXTBoard"),
            .product(name: "Bt463RAMDAC", package: "MacXTChips"),
            .product(name: "NeXTOpticalController", package: "MacXTBoard"),
            .product(name: "NeXTDMA", package: "MacXTBoard"),
            .product(name: "NeXTdimension", package: "MacXTDimension")
        ],
        // The emulation loop touches the machine's stored properties every instruction;
        // run-time exclusivity checks there cost about 10% of emulation speed.
        swiftSettings: [.unsafeFlags(["-enforce-exclusivity=unchecked"])] + releaseHardening),
        .testTarget(name: "MacXTTests", dependencies: ["MacXT"])
    ]
)
