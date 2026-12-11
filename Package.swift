// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MacXT",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "MacXT", targets: ["MacXT"])],
    dependencies: [
        .package(path: "Packages/EmulatorDisplay"),
        .package(path: "Packages/NeXTKMS"),
        .package(path: "Packages/OpticalECC"),
        .package(path: "Packages/Z8530"),
        .package(path: "Packages/EmulatorAudio"),
        .package(path: "../M68K"),
        .package(path: "../I860"),
        .package(path: "../DSP"),
        .package(path: "Packages/MC68HC68T1"),
        .package(path: "Packages/EmulatorMedia"),
        .package(path: "Packages/Intel82077"),
        .package(path: "Packages/SCSITargetKit"),
        .package(path: "Packages/NCR53C90"),
        .package(path: "Packages/MB8795Ethernet"),
        .package(path: "Packages/UserModeNetwork"),
        .package(path: "Packages/GuestBrowserHost"),
        .package(path: "Packages/PostScriptPrinting"),
        .package(path: "Packages/NeXTHardclock"),
        .package(path: "Packages/NeXTADB"),
        .package(path: "Packages/NeXTPrinterInterface"),
        .package(path: "Packages/NeXTTurboMemoryController"),
        .package(path: "Packages/Bt463RAMDAC"),
        .package(path: "Packages/NeXTOpticalController"),
        .package(path: "Packages/NeXTDMA"),
        .package(path: "Packages/NeXTdimension")
    ],
    targets: [
        .executableTarget(name: "MacXT", dependencies: [
            .product(name: "EmulatorDisplay", package: "EmulatorDisplay"),
            .product(name: "NeXTKMS", package: "NeXTKMS"),
            .product(name: "OpticalECC", package: "OpticalECC"),
            .product(name: "Z8530", package: "Z8530"),
            .product(name: "EmulatorAudio", package: "EmulatorAudio"),
            .product(name: "M68K", package: "M68K"),
            .product(name: "I860", package: "I860"),
            .product(name: "DSP", package: "DSP"),
            .product(name: "MC68HC68T1", package: "MC68HC68T1"),
            .product(name: "EmulatorMedia", package: "EmulatorMedia"),
            .product(name: "EmulatorMediaHost", package: "EmulatorMedia"),
            .product(name: "Intel82077", package: "Intel82077"),
            .product(name: "SCSITargetKit", package: "SCSITargetKit"),
            .product(name: "NCR53C90", package: "NCR53C90"),
            .product(name: "MB8795Ethernet", package: "MB8795Ethernet"),
            .product(name: "UserModeNetwork", package: "UserModeNetwork"),
            .product(name: "GuestBrowserHost", package: "GuestBrowserHost"),
            .product(name: "PostScriptPrinting", package: "PostScriptPrinting"),
            .product(name: "NeXTHardclock", package: "NeXTHardclock"),
            .product(name: "NeXTADB", package: "NeXTADB"),
            .product(name: "NeXTPrinterInterface", package: "NeXTPrinterInterface"),
            .product(name: "NeXTTurboMemoryController", package: "NeXTTurboMemoryController"),
            .product(name: "Bt463RAMDAC", package: "Bt463RAMDAC"),
            .product(name: "NeXTOpticalController", package: "NeXTOpticalController"),
            .product(name: "NeXTDMA", package: "NeXTDMA"),
            .product(name: "NeXTdimension", package: "NeXTdimension")
        ],
        // The emulation loop touches the machine's stored properties every instruction;
        // run-time exclusivity checks there cost about 10% of emulation speed.
        swiftSettings: [.unsafeFlags(["-enforce-exclusivity=unchecked"])]),
        .testTarget(name: "MacXTTests", dependencies: ["MacXT"])
    ]
)
