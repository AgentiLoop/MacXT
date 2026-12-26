// swift-tools-version: 6.0
// MacXTServices: Mac-side network services on the guest's private network.
// Each module keeps its own folder (sources, tests, CLEANROOM_SPEC.md, NOTICE.md, LICENSE,
// provenance) and stays a separate target and library product, so it can be moved to another
// parent or split back out by moving its folder and its entries here. See README.md.
// GuestBrowserHost and PostScriptPrinting moved to ../MacXTPlus.
import PackageDescription

let package = Package(
    name: "MacXTServices",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "UserModeNetwork", targets: ["UserModeNetwork"])
    ],
    dependencies: [
        .package(path: "../../../MacXTChips")
    ],
    targets: [
        .target(name: "UserModeNetwork", dependencies: [.product(name: "MB8795Ethernet", package: "MacXTChips")], path: "UserModeNetwork/Sources/UserModeNetwork"),
        .testTarget(name: "UserModeNetworkTests", dependencies: ["UserModeNetwork"], path: "UserModeNetwork/Tests/UserModeNetworkTests")
    ]
)
