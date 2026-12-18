import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// The window server's pixel loop run as a host routine (HostRoutines.swift) must leave a
// NeXT machine exactly as the instructions do: registers, RAM, video memory, the write
// counts the idle watch and the display read, and the instruction count.

/// SSP $04010000, PC $100. Two runs of the pixel loop, by default one onto the screen and
/// one into RAM, with a non-zero and a zero colour, then STOP #$2700.
private func pixelLoopROM(pixels: UInt32, targets: [UInt32] = [NeXTBus.videoBase + 0x100, NeXTBus.ramBase + 0x2000]) -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    func long(_ value: UInt32) -> [UInt16] { [UInt16(value >> 16), UInt16(truncatingIfNeeded: value)] }
    var words: [UInt16] = []
    for (colour, target) in zip([UInt32(0x1234_8421), 0xFFFF_0000], targets) {
        words += [0x203C] + long(colour)      // MOVE.L #colour,D0
        words += [0x227C] + long(pixels)      // MOVEA.L #pixels,A1
        words += [0x267C] + long(target)      // MOVEA.L #target,A3
        words += HostRoutines.pixelLoop
    }
    words += [0x4E72, 0x2700]                 // STOP #$2700
    for (index, word) in words.enumerated() {
        rom[0x100 + index * 2] = UInt8(word >> 8)
        rom[0x101 + index * 2] = UInt8(truncatingIfNeeded: word)
    }
    return rom
}

private struct MachineState: Equatable {
    var registers: Processor.Registers
    var pc: UInt32
    var instructions: Int
    var memoryWrites: Int
    var videoWrites: Int
    var ram: [UInt8]
    var video: [UInt8]

    init(_ machine: NeXTMachine) {
        registers = machine.cpu.registerSnapshot
        pc = machine.cpu.programCounter
        instructions = machine.instructions
        memoryWrites = machine.bus.memoryWrites
        videoWrites = machine.bus.videoWrites
        ram = machine.bus.ram
        video = machine.bus.video
    }

    /// Memory is compared with memcmp: the RAM is megabytes, and an element-wise comparison
    /// in a debug build takes seconds.
    static func == (lhs: Self, rhs: Self) -> Bool {
        func same(_ a: [UInt8], _ b: [UInt8]) -> Bool {
            a.count == b.count && a.withUnsafeBytes { x in b.withUnsafeBytes { y in memcmp(x.baseAddress, y.baseAddress, x.count) == 0 } }
        }
        return lhs.registers == rhs.registers && lhs.pc == rhs.pc && lhs.instructions == rhs.instructions
            && lhs.memoryWrites == rhs.memoryWrites && lhs.videoWrites == rhs.videoWrites
            && same(lhs.ram, rhs.ram) && same(lhs.video, rhs.video)
    }
}

// 2803 ends a batch just as the first loop ends (3 moves and 700 passes of 4).
@Test(arguments: [1, 3, 4, 7, 64, 1000, 2803, 100_000])
func pixelLoopRoutineLeavesTheMachineAsTheInstructionsDo(batch: Int) throws {
    try compareRoutineWithInstructions(pixels: 700, batch: batch)
}

/// A1 = 0 counts down through $FFFFFFFF, which sets N, and the loop goes on past the budget.
@Test(arguments: [4, 5, 9])
func pixelLoopRoutineCountsThroughZero(batch: Int) throws {
    try compareRoutineWithInstructions(pixels: 0, batch: batch, total: 1_000)
}

private func compareRoutineWithInstructions(pixels: UInt32, batch: Int, total: Int = 6_000) throws {
    let rom = pixelLoopROM(pixels: pixels)
    let routine = try NeXTMachine(rom: rom, model: .m68040)
    let plain = try NeXTMachine(rom: rom, model: .m68040)
    plain.runsHostRoutines = false
    let stepped = try NeXTMachine(rom: rom, model: .m68040)
    while routine.instructions < total, !routine.cpu.isStopped {
        try routine.run(instructions: batch)
        try plain.run(instructions: batch)
        // Registers and write counts after every batch; memory, which is megabytes, at the end.
        #expect(routine.cpu.registerSnapshot == plain.cpu.registerSnapshot && routine.instructions == plain.instructions
                && routine.bus.memoryWrites == plain.bus.memoryWrites && routine.bus.videoWrites == plain.bus.videoWrites,
                "batches of \(batch), at \(routine.instructions)")
    }
    #expect(MachineState(routine) == MachineState(plain))
    try stepped.runStepwise(instructions: routine.instructions)
    #expect(MachineState(routine) == MachineState(stepped))
    guard pixels > 0 else { return }
    #expect(routine.cpu.isStopped)
    // Both runs drew: 700 pixels on the screen and 700 in RAM.
    #expect(routine.bus.video[0x100 ..< 0x100 + 4] == [0x84, 0x21, 0x84, 0x21])
    #expect(routine.bus.ram[0x2000 + 2 * 699 ..< 0x2000 + 2 * 700] == [0, 0])
}

/// `bcopy`'s long loop: A0 = source, A1 = target, D0 = bytes - 32 (the loop runs while
/// D0 stays non-negative). The source is filled with a pattern first, then STOP #$2700.
private func copyLoopROM(bytes: UInt32, source: UInt32, target: UInt32) -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    func long(_ value: UInt32) -> [UInt16] { [UInt16(value >> 16), UInt16(truncatingIfNeeded: value)] }
    var words: [UInt16] = []
    words += [0x207C] + long(source)          // MOVEA.L #source,A0
    words += [0x203C] + long(bytes / 4 - 1)   // MOVE.L #longs-1,D0
    words += [0x2208]                         // fill: MOVE.L A0,D1
    words += [0x20C1]                         //       MOVE.L D1,(A0)+
    words += [0x51C8, 0xFFFA]                 //       DBRA D0,fill
    words += [0x207C] + long(source)          // MOVEA.L #source,A0
    words += [0x227C] + long(target)          // MOVEA.L #target,A1
    words += [0x203C] + long(bytes &- 32)     // MOVE.L #bytes-32,D0
    words += HostRoutines.copyLoop
    words += [0x4E72, 0x2700]                 // STOP #$2700
    for (index, word) in words.enumerated() {
        rom[0x100 + index * 2] = UInt8(word >> 8)
        rom[0x101 + index * 2] = UInt8(truncatingIfNeeded: word)
    }
    return rom
}

private func compareCopyLoop(bytes: UInt32, target: UInt32, batch: Int) throws {
    let rom = copyLoopROM(bytes: bytes, source: NeXTBus.ramBase + 0x4_0000, target: target)
    let routine = try NeXTMachine(rom: rom, model: .m68040)
    let plain = try NeXTMachine(rom: rom, model: .m68040)
    plain.runsHostRoutines = false
    while !routine.cpu.isStopped, routine.instructions < 200_000 {
        try routine.run(instructions: batch)
        try plain.run(instructions: batch)
        #expect(routine.cpu.registerSnapshot == plain.cpu.registerSnapshot && routine.instructions == plain.instructions
                && routine.bus.memoryWrites == plain.bus.memoryWrites && routine.bus.videoWrites == plain.bus.videoWrites,
                "batches of \(batch), at \(routine.instructions)")
    }
    #expect(routine.cpu.isStopped)
    #expect(MachineState(routine) == MachineState(plain))
}

// 4 KiB from RAM to RAM and onto the screen; 4100 bytes leaves a part pass for the tail.
@Test(arguments: [1, 7, 10, 64, 1000, 100_000])
func copyLoopRoutineLeavesTheMachineAsTheInstructionsDo(batch: Int) throws {
    try compareCopyLoop(bytes: 4096, target: NeXTBus.ramBase + 0x8_0000, batch: batch)
    try compareCopyLoop(bytes: 4096, target: NeXTBus.videoBase + 0x100, batch: batch)
    try compareCopyLoop(bytes: 4100, target: NeXTBus.ramBase + 0x8_0002, batch: batch)
}

/// Host time of an 8 MiB copy with and without the routine. Informative only.
@Test func copyLoopRoutineTiming() throws {
    var seconds: [Bool: Double] = [:]
    for routines in [false, true] {
        let machine = try NeXTMachine(rom: copyLoopROM(bytes: 8 << 20, source: NeXTBus.ramBase + 0x10_0000,
                                                       target: NeXTBus.ramBase + 0x100_0000), model: .m68040)
        machine.runsHostRoutines = routines
        let start = ProcessInfo.processInfo.systemUptime
        while !machine.cpu.isStopped { try machine.run(instructions: 1_000_000) }
        seconds[routines] = ProcessInfo.processInfo.systemUptime - start
    }
    print(String(format: "TIMING copy loop, 8 MiB: %.1f ms as instructions, %.1f ms as a host routine",
                 seconds[false]! * 1000, seconds[true]! * 1000))
}

/// Host time of a 1920×1080 screen's worth of pixels with and without the routine.
/// Informative only; release builds give the meaningful figure.
@Test func pixelLoopRoutineTiming() throws {
    let pixels = 1920 * 1080
    var seconds: [Bool: Double] = [:]
    for routines in [false, true] {
        let machine = try NeXTMachine(rom: pixelLoopROM(pixels: UInt32(pixels / 2), targets: [NeXTBus.ramBase + 0x10_0000, NeXTBus.ramBase + 0x50_0000]), model: .m68040)
        machine.runsHostRoutines = routines
        let start = ProcessInfo.processInfo.systemUptime
        while !machine.cpu.isStopped { try machine.run(instructions: 1_000_000) }
        seconds[routines] = ProcessInfo.processInfo.systemUptime - start
    }
    print(String(format: "TIMING pixel loop, 1920x1080 pixels: %.1f ms as instructions, %.1f ms as a host routine",
                 seconds[false]! * 1000, seconds[true]! * 1000))
}
