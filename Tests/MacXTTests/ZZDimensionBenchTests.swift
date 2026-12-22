import NeXTdimension
import SCSITargetKit
// TEMPORARY benchmark (not to be committed).
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine
import i860Xp

/// MACXT_NDB_HD: disk copy. MACXT_NDB_MODE: cube | nd | turbo. MACXT_NDB_LIMIT millions, MACXT_NDB_STEP millions.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_NDB_HD"] != nil))
func benchDimension() throws {
    let env = ProcessInfo.processInfo.environment
    let hd = try SCSITarget(writableDisk: URL(fileURLWithPath: try #require(env["MACXT_NDB_HD"])))
    let mode = env["MACXT_NDB_MODE"] ?? "nd"
    let home = NSHomeDirectory()
    let rom = mode == "turbo" ? home + "/Downloads/NeXTROMS/68040 (turbo)/Rev_3.3_v74.BIN" : home + "/Downloads/NeXTROMS/68040/Rev_2.5_v66.BIN"
    let board = mode == "nd" ? try Data(contentsOf: URL(fileURLWithPath: home + "/Downloads/NeXTROMS/NeXTDimension/dimension_eeprom.bin")) : nil
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: rom)), model: .m68040,
                                  machine: mode == "turbo" ? .colorStationTurbo : .cube, scsiTargets: [0: hd], dimensionROM: board)
    machine.bus.clockSeconds = 1_796_000_000 // the same start every time
    let limit = (Int(env["MACXT_NDB_LIMIT"] ?? "900") ?? 900) * 1_000_000
    let step = (Int(env["MACXT_NDB_STEP"] ?? "100") ?? 100) * 1_000_000
    let skip = env["MACXT_NDB_NOSKIP"] == nil
    var lastExecuted: UInt64 = 0, lastIdle = 0, last68kIdle = 0
    let begin = ProcessInfo.processInfo.systemUptime
    while machine.instructions < limit {
        let start = ProcessInfo.processInfo.systemUptime
        let end = machine.instructions + step
        while machine.instructions < end { try machine.run(instructions: 6250, skippingIdle: skip) }
        let seconds = ProcessInfo.processInfo.systemUptime - start
        let executed = machine.bus.dimension?.cpu.executed ?? 0, idle = machine.bus.dimension?.idleInstructions ?? 0
        let idle68k = machine.idleInstructions
        var line = String(format: "NDB %@ %4dM  %.2f s  68k ran %.1fM skipped %.1fM (%.1f MIPS over what ran)", mode, machine.instructions / 1_000_000, seconds,
                          Double(step - (idle68k - last68kIdle)) / 1e6, Double(idle68k - last68kIdle) / 1e6, Double(step - (idle68k - last68kIdle)) / seconds / 1e6)
        if board != nil {
            // `executed` restarts at an i860 reset.
            let ran = executed >= lastExecuted ? executed - lastExecuted : executed
            line += String(format: " | i860 ran %.1fM skipped %.1fM pc $%08X", Double(ran) / 1e6, Double(idle - lastIdle) / 1e6, try #require(machine.bus.dimension).cpu.pc)
        }
        print(line)
        lastExecuted = executed; lastIdle = idle; last68kIdle = idle68k
    }
    print(String(format: "NDB %@ total %.2f s", mode, ProcessInfo.processInfo.systemUptime - begin))
    print("NDB STATE " + stateLine(machine))
    guard env["MACXT_NDB_DRAG"] != nil else { return }
    // Drag the File Viewer by its title bar, back and forth.
    func run(_ millions: Int) throws {
        let end = machine.instructions + millions * 1_000_000
        while machine.instructions < end { try machine.run(instructions: 6250, skippingIdle: skip) }
    }
    func picture() -> [UInt8] { machine.bus.dimension.map { Array($0.board.vram.prefix(1152 * 832 * 4)) } ?? machine.bus.video }
    machine.mouseMove(dx: -4000, dy: -4000); try run(30)
    machine.mouseMove(dx: 412, dy: 11); try run(30)
    let before = picture()
    machine.mouseButton(left: true, down: true); try run(4)
    setlinebuf(stdout)
    print("NDB DRAG START pid \(ProcessInfo.processInfo.processIdentifier)")
    try? "\(ProcessInfo.processInfo.processIdentifier)".write(toFile: "/tmp/macxt-nd/drag.pid", atomically: true, encoding: .utf8)
    let rounds = Int(env["MACXT_NDB_DRAG"] ?? "40") ?? 40
    let e0 = machine.bus.dimension?.cpu.executed ?? 0, i0 = machine.bus.dimension?.idleInstructions ?? 0, k0 = machine.idleInstructions
    let r0 = machine.restInstructions
    let pause = Int(env["MACXT_NDB_DRAGSTEP"] ?? "100") ?? 100 // in 100,000 instructions
    let start = ProcessInfo.processInfo.systemUptime
    var changes = 0, last = before
    for round in 0..<rounds {
        let forward = round % 8 < 4
        machine.mouseMove(dx: forward ? 40 : -40, dy: forward ? 30 : -30)
        let end = machine.instructions + pause * 100_000
        while machine.instructions < end { try machine.run(instructions: 6250, skippingIdle: skip) }
        let now = picture()
        if now != last { changes += 1; last = now }
    }
    let seconds = ProcessInfo.processInfo.systemUptime - start
    let total = rounds * pause * 100_000, idle = machine.idleInstructions - k0
    let rest = Double(machine.restInstructions - r0) / 6.25e6
    var line = String(format: "NDB %@ DRAG busy %.2f s + rest %.2f s = %.2f s in the window, for %.1f guest s: 68k ran %.1fM skipped %.1fM; pictures changed %d of %d", mode, seconds,
                      rest, seconds + rest, Double(total) / 6.25e6, Double(total - idle) / 1e6, Double(idle) / 1e6, changes, rounds)
    if let dimension = machine.bus.dimension {
        line += String(format: " | i860 ran %.1fM skipped %.1fM", Double(dimension.cpu.executed - e0) / 1e6, Double(dimension.idleInstructions - i0) / 1e6)
    }
    print(line)
    print("NDB moved pixels vs before: \(zip(before, last).reduce(0) { $0 + ($1.0 != $1.1 ? 1 : 0) })")
    print("NDB STATE " + stateLine(machine))
}

/// The board alone from reset: its ROM's self-test, until the i860 waits for the host.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_NDB_ROM"] != nil))
func benchDimensionROM() throws {
    let rom = try Data(contentsOf: URL(fileURLWithPath: NSHomeDirectory() + "/Downloads/NeXTROMS/NeXTDimension/dimension_eeprom.bin"))
    var board = DimensionBoard(rom: rom)
    var cpu = i860Xp()
    cpu.reset()
    let start = ProcessInfo.processInfo.systemUptime
    var ran = 0
    while ran < 180_000_000 { ran += cpu.run(memory: &board, instructions: 2700) }
    let seconds = ProcessInfo.processInfo.systemUptime - start
    print(String(format: "NDROM %d instructions in %.2f s = %.1f million a second", ran, seconds, Double(ran) / seconds / 1e6))
    print("NDROM STATE " + boardLine(cpu, board))
}

private func fnv(_ bytes: [UInt8]) -> UInt64 {
    bytes.withUnsafeBufferPointer { buffer in
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        var index = 0
        // Eight bytes at a time: this is a fingerprint, not FNV proper.
        buffer.withMemoryRebound(to: UInt64.self) { words in
            for word in words { hash = (hash ^ word) &* 0x0000_0100_0000_01B3 }
            index = words.count * 8
        }
        while index < buffer.count { hash = (hash ^ UInt64(buffer[index])) &* 0x0000_0100_0000_01B3; index += 1 }
        return hash
    }
}

/// Everything that tells two runs apart.
private func stateLine(_ machine: NeXTMachine) -> String {
    var line = String(format: "68k pc %08X idle %d rest %d ram %016llX video %016llX", machine.cpu.programCounter, machine.idleInstructions,
                      machine.restInstructions, fnv(machine.bus.ram), fnv(machine.bus.video))
    if let dimension = machine.bus.dimension { line += " | " + boardLine(dimension.cpu, dimension.board) + " skipped \(dimension.idleInstructions)" }
    return line
}

private func boardLine(_ cpu: i860Xp, _ board: DimensionBoard) -> String {
    var registers: UInt64 = 0xCBF2_9CE4_8422_2325
    for index in 0..<32 { registers = (registers ^ UInt64(cpu[r: index]) ^ UInt64(cpu[f: index]) << 32) &* 0x0000_0100_0000_01B3 }
    for register in [i860Xp.ControlRegister.fir, .psr, .dirbase, .db, .fsr, .epsr] { registers = (registers ^ UInt64(cpu[register])) &* 0x0000_0100_0000_01B3 }
    return String(format: "i860 pc %08X executed %llu regs %016llX ram %016llX vram %016llX activity %d", cpu.pc, cpu.executed, registers,
                  fnv(board.ram), fnv(board.vram), board.activity)
}
