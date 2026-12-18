import Foundation
import GuestScreen
import SCSITargetKit
import Testing
import UserModeNetwork
@testable import MacXTCore
@testable import MacXTMachine

// Opt-in: runs a hard disk through the app's own emulation thread (Emulator) on a cube with
// the NeXTdimension board, as the app builds it, and logs once a second of host time what
// the window would be handed: guest instructions, frame, and whether the board's picture
// is the latest. Disposable disk only.
// MACXT_SWITCH_HD, MACXT_SWITCH_ROM, MACXT_SWITCH_ND, optional
// MACXT_SWITCH_SCREEN (1920x1080), MACXT_SWITCH_XP, MACXT_SWITCH_SECONDS (150).
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SWITCH_HD"] != nil))
func dimensionSwitchTiming() throws {
    let env = ProcessInfo.processInfo.environment
    var hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_SWITCH_HD"])))
    hd.clockTime = Int(Date().timeIntervalSince1970)
    var targets = [0: hd]
    if env["MACXT_SWITCH_CD"] != nil { targets[1] = try SCSITarget(cdROMDrive: nil) }
    let screen = ScreenSize.all.first { $0.option == env["MACXT_SWITCH_SCREEN"] } ?? .standard
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: try #require(env["MACXT_SWITCH_ROM"]))),
                                  model: .m68040, machine: .cubeTurbo, screen: .standard, scsiTargets: targets,
                                  dimensionROM: Data(contentsOf: URL(fileURLWithPath: try #require(env["MACXT_SWITCH_ND"]))),
                                  dimensionScreen: screen, floppyDrive: true)
    machine.bus.verboseBoot = false
    if env["MACXT_SWITCH_XP"] != nil { machine.bus.dimension?.cpu.reset(model: .n11) }
    machine.bus.atcFrameCountsEnabled = env["MACXT_SWITCH_ATC"] != nil
    let network = env["MACXT_SWITCH_NET"] != nil ? UserNetwork() : nil
    machine.bus.network = network
    defer { network?.stop() }
    let emulator = Emulator(machine: machine)
    emulator.start()
    defer { emulator.stop() }
    let started = ProcessInfo.processInfo.systemUptime
    var lastFrame = -1
    var firstBoard: Double?
    for second in 1...(Int(env["MACXT_SWITCH_SECONDS"] ?? "150") ?? 150) {
        Thread.sleep(until: Date(timeIntervalSinceNow: max(0, started + Double(second) - ProcessInfo.processInfo.systemUptime)))
        let latest = emulator.latest()
        if firstBoard == nil, latest.dimensionIsLatest { firstBoard = Double(second) }
        print("SWITCH \(second) s guest \(latest.instructions / 1_000_000)M frame \(latest.frame)\(latest.frame == lastFrame ? "" : "*") board latest \(latest.dimensionIsLatest) enabled \(latest.dimensionEnabled) PC $\(String(latest.programCounter, radix: 16)) \(latest.failure ?? "")")
        lastFrame = latest.frame
        if let shots = env["MACXT_SWITCH_SHOTS"] {
            _ = Windowless.writePNG(NeXTBus.rgba(video: latest.video, turbo: true), width: ScreenSize.standard.width, height: ScreenSize.standard.height,
                                    to: "\(shots)/main-\(second).png")
            if let board = latest.dimension {
                _ = Windowless.writePNG(board, width: screen.width, height: screen.height, to: "\(shots)/nd-\(second).png")
            }
        }
    }
    print("SWITCH first board picture at \(firstBoard.map { "\($0) s" } ?? "never")")
}
