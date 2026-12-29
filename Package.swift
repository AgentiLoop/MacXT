// swift-tools-version: 6.0
import PackageDescription

// Flags for the release build only (Documentation/APP_HARDENING.md): no local symbols in the symbol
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
        .package(url: "https://github.com/AgentiLoop/MacXTChips.git", revision: "9f67dbe979aed545b72bc3b1c4bc6112a1505b03"),
        .package(url: "https://github.com/AgentiLoop/MacXTCore.git", revision: "f25c3b28259d7c685ca28cfad238c2402c550e38"),
        .package(url: "https://github.com/AgentiLoop/MacXTMachine.git", revision: "46b211f808987ed53569350b4b88bb133884212d")
    ],
    targets: [
        .executableTarget(name: "MacXT", dependencies: [
            .product(name: "MacXTCore", package: "MacXTCore")
        ], swiftSettings: releaseHardening),
        .testTarget(name: "MacXTTests", dependencies: [
            .product(name: "MacXTCore", package: "MacXTCore"),
            .product(name: "MacXTMachine", package: "MacXTMachine")
        ])
    ]
)
