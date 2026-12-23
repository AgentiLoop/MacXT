import Foundation
import M68K
import SCSITargetKit
import Testing
@testable import MacXTMachine

// Wait loops passed over (WaitLoop.swift, CLEANROOM_SPEC.md 3.8.7) leave the machine exactly
// where running them does: against the one-instruction-at-a-time reference on small loops, and
// against the same machine without skipping on real systems.

/// A ROM whose program sets the system timer to 1,000 microseconds, lets it interrupt and goes
/// round `loop`; the timer's handler adds 1 to $04000200 and to D7, which the loops leave alone.
private func waitingROM(_ loop: [UInt8]) -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0x01, 0, 0x01, 0])
    rom.replaceSubrange(0x78..<0x7C, with: [0x01, 0, 0x02, 0])      // level 6 autovector
    let start: [UInt8] = [
        0x23, 0xFC, 0x20, 0, 0, 0, 2, 0, 0x78, 0,    // MOVE.L #$20000000,$02007800 (mask)
        0x13, 0xFC, 0, 0x03, 2, 1, 0x60, 0,          // MOVE.B #$03,$02016000
        0x13, 0xFC, 0, 0xE8, 2, 1, 0x60, 1,          // MOVE.B #$E8,$02016001
        0x13, 0xFC, 0, 0xC0, 2, 1, 0x60, 4,          // MOVE.B #$C0,$02016004 (load, enable)
        0x46, 0xFC, 0x20, 0,                         // MOVE.W #$2000,SR
    ]
    rom.replaceSubrange(0x100..<0x100 + start.count + loop.count, with: start + loop)
    let handler: [UInt8] = [
        0x52, 0xB9, 4, 0, 2, 0,                      // ADDQ.L #1,$04000200
        0x52, 0x87,                                  // ADDQ.L #1,D7
        0x4A, 0x39, 2, 1, 0x60, 4,                   // TST.B $02016004 (releases the interrupt)
        0x4E, 0x73,                                  // RTE
    ]
    rom.replaceSubrange(0x200..<0x200 + handler.count, with: handler)
    return rom
}

private struct Waiting: CustomTestStringConvertible {
    let testDescription: String
    let loop: [UInt8]
    var isWaitLoop = true
}

private let tst: [UInt8] = [0x4A, 0xB9, 4, 0, 1, 0], nop: [UInt8] = [0x4E, 0x71]
private func branch(back bytes: Int) -> [UInt8] { [0x60, UInt8(truncatingIfNeeded: -bytes - 2)] }
private let waitings = [
    Waiting(testDescription: "branch to itself", loop: branch(back: 0)),
    Waiting(testDescription: "polls memory", loop: tst + branch(back: 6)),
    // MOVE.L $04000100,D0; ADDQ.L #1,D0; MOVE.L D0,D1; CLR.L D0: other registers at each step
    Waiting(testDescription: "computes", loop: [0x20, 0x39, 4, 0, 1, 0, 0x52, 0x80, 0x22, 0, 0x42, 0x80] + branch(back: 12)),
    Waiting(testDescription: "61 instructions", loop: (0..<60).flatMap { _ in nop } + branch(back: 120)),
    // MOVE.W #$2700,SR; NOP; MOVE.W #$2000,SR: interrupts come in at some places only
    Waiting(testDescription: "masks interrupts", loop: [0x46, 0xFC, 0x27, 0] + nop + [0x46, 0xFC, 0x20, 0] + branch(back: 10), isWaitLoop: false),
    Waiting(testDescription: "counts", loop: [0x52, 0x80] + branch(back: 2), isWaitLoop: false),        // ADDQ.L #1,D0
    // MOVE.L $0201A000,D0: polls the microsecond clock
    Waiting(testDescription: "polls a device", loop: [0x20, 0x39, 2, 1, 0xA0, 0] + branch(back: 6), isWaitLoop: false),
]

@Test(arguments: waitings, CPUModel.allCases)
private func aMachineThatSkipsIsWhereOneThatRunsIs(waiting: Waiting, model: CPUModel) throws {
    let rom = waitingROM(waiting.loop)
    let skipping = try NeXTMachine(rom: rom, model: model), reference = try NeXTMachine(rom: rom, model: model)
    var state: UInt64 = 0x4E65_5854
    func random(_ limit: Int) -> Int {
        state ^= state >> 12; state ^= state << 25; state ^= state >> 27
        return Int((state &* 0x2545_F491_4F6C_DD1D) >> 33) % limit
    }
    for piece in 0..<400 {
        let count = [1 + random(5), random(300), random(4000)][random(3)]
        try skipping.run(instructions: count, skippingIdle: true)
        try reference.runStepwise(instructions: count)
        #expect(skipping.instructions == reference.instructions)
        #expect(skipping.cpu.m68040 == reference.cpu.m68040, "piece \(piece)")
        #expect(skipping.bus.deviceMicroseconds == reference.bus.deviceMicroseconds)
        #expect(skipping.bus.pendingInterruptBits == reference.bus.pendingInterruptBits)
        // The word the loop may look at changes behind the processor's back, and input comes.
        switch random(8) {
        case 0:
            let byte = UInt8(random(256))
            for machine in [skipping, reference] { machine.bus.ram[0x103] = byte }
        case 1:
            for machine in [skipping, reference] { machine.key(UInt8(random(1) + 0x10), down: piece % 2 == 0) }
        default: break
        }
    }
    #expect(skipping.bus.ram == reference.bus.ram)
    #expect(try reference.bus.longRead(at: 0x0400_0200) > 20)
    #expect(waiting.isWaitLoop ? skipping.idleInstructions > reference.instructions * 3 / 4 : skipping.idleInstructions == 0)
}

/// Boots `MACXT_WAIT_HD` twice, with and without passing over wait loops, and compares
/// processor, memory, picture and disk. `MACXT_WAIT_CPU` 68040 or 68060, `MACXT_WAIT_BOARD` a
/// `MachineType`, `MACXT_WAIT_LIMIT` millions of instructions, `MACXT_WAIT_NOJIT`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_WAIT_HD"] != nil))
func aBootThatSkipsEndsWhereOneThatRunsDoes() throws {
    let env = ProcessInfo.processInfo.environment
    let source = URL(fileURLWithPath: try #require(env["MACXT_WAIT_HD"]))
    let model = CPUModel(rawValue: env["MACXT_WAIT_CPU"] ?? "68040") ?? .m68040
    let board = MachineType.allCases.first { "\($0)" == env["MACXT_WAIT_BOARD"] } ?? .cube
    let roms = NSHomeDirectory() + "/Downloads/NeXTROMS/"
    let rom = try Data(contentsOf: URL(fileURLWithPath: roms + (board.isTurbo ? "68040 (turbo)/Rev_3.3_v74.BIN" : "68040/Rev_2.5_v66.BIN")))
    let limit = (Int(env["MACXT_WAIT_LIMIT"] ?? "") ?? 1500) * 1_000_000
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-wait-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    func boot(skipping: Bool) throws -> (NeXTMachine, URL) {
        let copy = folder.appendingPathComponent(skipping ? "skipping.img" : "running.img")
        try FileManager.default.copyItem(at: source, to: copy)
        var disk = try SCSITarget(writableDisk: copy)
        disk.clockTime = 1_000_000_000
        let machine = try NeXTMachine(rom: rom, model: model, machine: board, scsiTargets: [0: disk])
        machine.clockSeconds = 1_000_000_000
        if env["MACXT_WAIT_NOJIT"] == nil { machine.blocks = MC68040BlockCache() }
        let started = ProcessInfo.processInfo.systemUptime
        while machine.instructions < limit { try machine.run(instructions: 6250, skippingIdle: skipping) }
        print(String(format: "WAIT %@ %@ skipping %@: %.2f s, %.0f million of %.0f passed over", "\(model)", "\(board)", "\(skipping)",
                     ProcessInfo.processInfo.systemUptime - started, Double(machine.idleInstructions) / 1e6, Double(machine.instructions) / 1e6))
        return (machine, copy)
    }
    let (skipped, skippedDisk) = try boot(skipping: true), (ran, ranDisk) = try boot(skipping: false)
    #expect(skipped.cpu.m68040 == ran.cpu.m68040 && skipped.instructions == ran.instructions)
    #expect(skipped.bus.ram == ran.bus.ram)
    #expect(skipped.bus.video == ran.bus.video)
    #expect(try Data(contentsOf: skippedDisk, options: .alwaysMapped) == Data(contentsOf: ranDisk, options: .alwaysMapped))
    #expect(skipped.idleInstructions > 0 && ran.idleInstructions == 0)
}
