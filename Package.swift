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
        .package(url: "https://github.com/AgentiLoop/MacXTChips.git", revision: "21099a9b45dc5a4ec9c67c86e97510945cb0aa22"),
        .package(url: "https://github.com/AgentiLoop/MacXTCore.git", revision: "53a1782860070b47459be11a6171984fa8959396"),
        .package(url: "https://github.com/AgentiLoop/MacXTMachine.git", revision: "2a51816fdf65950ac0a24505c1bbee41f1fca074")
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
