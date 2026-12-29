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
        .package(url: "https://github.com/AgentiLoop/MacXTCore.git", revision: "b33db28ce79223ecd4c03ad7b082faf35d4f530b"),
        .package(url: "https://github.com/AgentiLoop/MacXTMachine.git", revision: "eec771331cea96f8936956a48a0c865de6e62fed")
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
