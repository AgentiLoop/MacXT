// TEMP exploration: boot as the app does (Emulator loop, network) with the tools floppy.
import EmulatorMedia
import NeXTdimension
import SCSITargetKit
import UserModeNetwork
import Foundation
import Testing
@testable import MacXTCore

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_FA_HD"] != nil))
func exploreFloppyAppBoot() throws {
    let env = ProcessInfo.processInfo.environment
    var hd = try SCSITarget(writableDisk: URL(fileURLWithPath: env["MACXT_FA_HD"]!))
    hd.clockTime = Int(Date().timeIntervalSince1970)
    var targets = [0: hd]
    targets[1] = try SCSITarget(cdROMDrive: nil)
    targets[1]?.clockTime = hd.clockTime
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: env["MACXT_FA_ROM"]!)), model: .m68040,
                                  machine: MachineType(color: env["MACXT_FA_COLOR"] != nil, turbo: env["MACXT_FA_TURBO"] != nil),
                                  screen: env["MACXT_FA_HDSCREEN"] != nil ? (ScreenSize.all.first { $0.option == "1920x1080" } ?? .standard) : .standard,
                                  scsiTargets: targets, floppyDrive: true,
                                  speed: MachineSpeed(rawValue: Int(env["MACXT_FA_SPEED"] ?? "1")!)!)
    try machine.insert(Media(url: URL(fileURLWithPath: env["MACXT_FA_FLOPPY"]!), writable: false), in: .floppy)
    if env["MACXT_FA_NET"] != nil {
        let network = UserNetwork()
        machine.bus.network = network
    }
    let emulator = Emulator(machine: machine)
    emulator.start()
    let seconds = Double(env["MACXT_FA_SECONDS"] ?? "90")!
    let start = ProcessInfo.processInfo.systemUptime
    while ProcessInfo.processInfo.systemUptime - start < seconds { Thread.sleep(forTimeInterval: 1) }
    emulator.stop()
    Thread.sleep(forTimeInterval: 1)
    let text = try guestScreenText(machine, savingTo: env["MACXT_FA_OUT"])
    print("FA TEXT " + text.joined(separator: " | "))
}
