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
        .package(url: "https://github.com/AgentiLoop/MacXTChips.git", revision: "310a54cb5dced4cb7f7de6b69283eeab58f90305"),
        .package(url: "https://github.com/AgentiLoop/MacXTCore.git", revision: "90a9176e973aa587d119aaca9ffe122a84900492"),
        .package(url: "https://github.com/AgentiLoop/MacXTMachine.git", revision: "b2f187602abb1098467303fc1ca142141244cb88")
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
