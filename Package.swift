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
        .package(path: "../MacXTChips"),
        .package(url: "https://github.com/AgentiLoop/MacXTCore.git", revision: "5c03e7348085528bd71f08ce2161ea2a6e017cdf"),
        .package(url: "https://github.com/AgentiLoop/MacXTMachine.git", revision: "107295f2c44a6b1178b8b0fa62c093f9c0a3d1bf")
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
