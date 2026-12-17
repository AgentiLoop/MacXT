// swift-tools-version: 6.0
// MacXTHost: Mac-side services the emulator uses: display, sound, disk images.
// Each module keeps its own folder (sources, tests, CLEANROOM_SPEC.md, NOTICE.md, LICENSE,
// provenance) and stays a separate target and library product, so it can be moved to another
// parent or split back out by moving its folder and its entries here. See README.md.
import PackageDescription

let package = Package(
    name: "MacXTHost",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "EmulatorDisplay", targets: ["EmulatorDisplay"]),
        .library(name: "EmulatorAudio", targets: ["EmulatorAudio"]),
        .library(name: "EmulatorMedia", targets: ["EmulatorMedia"]),
        .library(name: "EmulatorMediaHost", targets: ["EmulatorMediaHost"])
    ],
    dependencies: [],
    targets: [
        .target(name: "EmulatorDisplay", dependencies: [], path: "EmulatorDisplay/Sources/EmulatorDisplay"),
        .testTarget(name: "EmulatorDisplayTests", dependencies: ["EmulatorDisplay"], path: "EmulatorDisplay/Tests/EmulatorDisplayTests"),
        .target(name: "EmulatorAudio", dependencies: [], path: "EmulatorAudio/Sources/EmulatorAudio"),
        .testTarget(name: "EmulatorAudioTests", dependencies: ["EmulatorAudio"], path: "EmulatorAudio/Tests/EmulatorAudioTests"),
        .target(name: "EmulatorMedia", dependencies: [], path: "EmulatorMedia/Sources/EmulatorMedia"),
        .target(name: "EmulatorMediaHost", dependencies: ["EmulatorMedia"], path: "EmulatorMedia/Sources/EmulatorMediaHost"),
        .testTarget(name: "EmulatorMediaTests", dependencies: ["EmulatorMedia"], path: "EmulatorMedia/Tests/EmulatorMediaTests")
    ]
)
