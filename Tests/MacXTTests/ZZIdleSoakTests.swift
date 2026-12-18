import SCSITargetKit
// TEMPORARY exploration (not to be committed).
// Boots a copy of a hard disk and lets the guest sit for hours of its own time, passing
// over its idle loop as the window app does, to see whether the machine stops.
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SOAK_HD"] != nil))
func exploreIdleSoak() throws {
    let env = ProcessInfo.processInfo.environment
    var hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_SOAK_HD"])))
    hd.clockTime = Int(Date().timeIntervalSince1970)
    let rom = env["MACXT_SOAK_ROM"] ?? NSHomeDirectory() + "/Downloads/NeXTROMS/68040 (turbo)/Rev_3.3_v74.BIN"
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040,
                                  machine: .init(color: env["MACXT_SOAK_MONO"] == nil, turbo: env["MACXT_SOAK_NONTURBO"] == nil),
                                  screen: env["MACXT_SOAK_STANDARD"] == nil ? .hd : .standard,
                                  scsiTargets: [0: hd], floppyDrive: true)
    let hours = Double(env["MACXT_SOAK_HOURS"] ?? "13") ?? 13
    let hostLimit = Double(env["MACXT_SOAK_HOST_SECONDS"] ?? "520") ?? 520
    let second = NeXTBus.instructions(forMicroseconds: 1_000_000)
    let started = ProcessInfo.processInfo.systemUptime
    var seconds = 0
    var lastIdle = 0, lastWrites = 0
    func line(_ label: String) {
        let idle = machine.idleInstructions - lastIdle, writes = machine.bus.videoWrites - lastWrites
        lastIdle = machine.idleInstructions
        lastWrites = machine.bus.videoWrites
        print(String(format: "SOAK %@ guest %02d:%02d:%02d host %.0fs instr %dM idle+%dM videoWrites+%d PC $%08X stopped=%@",
                     label, seconds / 3600, seconds / 60 % 60, seconds % 60,
                     ProcessInfo.processInfo.systemUptime - started, machine.instructions / 1_000_000,
                     idle / 1_000_000, writes, machine.cpu.programCounter, String(machine.cpu.isStopped)))
    }
    while Double(seconds) < hours * 3600 {
        let before = machine.instructions
        do {
            try machine.run(instructions: second, skippingIdle: true)
        } catch {
            line("FAILED \(error)")
            Issue.record("machine failed: \(error)")
            return
        }
        if machine.instructions == before {
            line("CPU STOPPED")
            Issue.record("CPU stopped")
            return
        }
        seconds += 1
        if seconds % 300 == 0 || (seconds < 300 && seconds % 30 == 0) { line("ok") }
        if ProcessInfo.processInfo.systemUptime - started > hostLimit { line("host time up"); return }
    }
    line("done")
}
