import Foundation
import i860Xp
import Testing
@testable import NeXTdimension

// A board that sleeps through its i860's wait loops against one that runs every instruction
// (CLEANROOM_SPEC.md 3.13): the same processor, memory and registers after every step.

private func boardROM(_ program: [UInt32]) -> Data {
    precondition(program.count <= 64, "the ROM ends 256 bytes after the reset address")
    var rom = Data(repeating: 0, count: 128 * 1024)
    for (index, word) in program.enumerated() {
        for byte in 0..<4 { rom[0x1FF00 + index * 4 + byte] = UInt8(truncatingIfNeeded: word >> UInt32(byte * 8)) }
    }
    return rom
}

private let nop: UInt32 = 0xA000_0000
private func imm(_ opcode: UInt32, _ value: UInt32, _ src2: UInt32, _ dest: UInt32) -> UInt32 {
    opcode << 26 | src2 << 21 | dest << 16 | value & 0xFFFF
}
private func loadLong(_ offset: UInt32, _ base: UInt32, _ dest: UInt32) -> UInt32 { imm(0x05, offset & ~3 | 1, base, dest) }
private func storeLong(_ src: UInt32, _ offset: UInt32, _ base: UInt32) -> UInt32 {
    0x07 << 26 | base << 21 | (offset >> 11 & 0x1F) << 16 | src << 11 | offset & 0x7FC | 1
}
private func storeControl(_ src: UInt32, _ register: UInt32) -> UInt32 { 0x0E << 26 | register << 21 | src << 11 }
private func branch(_ words: Int) -> UInt32 { 0x1A << 26 | UInt32(truncatingIfNeeded: words) & 0x03FF_FFFF }

private struct Loop: CustomTestStringConvertible {
    var fillers: Int
    /// The loop looks at control register 0, which changes at each blanking.
    var pollsBlank = false
    /// The loop counts its laps in a register, so it never comes back to the same state.
    var counts = false
    var testDescription: String { "\(fillers) fillers\(pollsBlank ? ", polls" : "")\(counts ? ", counts" : "")" }

    /// From reset and at each interrupt (the i860 has one vector for both): adds 1 to main
    /// memory's first long, takes the blanking interrupt, lets it come again, and waits.
    var program: [UInt32] {
        let body = [loadLong(0x100, 3, 4)] + (pollsBlank ? [loadLong(4, 1, 5)] : []) + (counts ? [imm(0x21, 1, 9, 9)] : [])
            + [UInt32](repeating: nop, count: fillers)
        return [imm(0x3B, 0xFF80, 0, 1), imm(0x3B, 0xF800, 0, 3),
                loadLong(4, 3, 6), imm(0x21, 1, 6, 6), storeLong(6, 4, 3),
                imm(0x39, 0x40, 0, 2), storeLong(2, 4, 1),              // board address $FF800000
                imm(0x39, 0x10, 0, 7), storeControl(7, 1)]              // psr: interrupts on
            + body + [branch(-body.count - 1), nop]
    }
}

@Test(arguments: [Loop(fillers: 0), Loop(fillers: 1), Loop(fillers: 6), Loop(fillers: 41), Loop(fillers: 3, pollsBlank: true),
                  Loop(fillers: 2, counts: true)])
private func aSleepingBoardIsWhereAWakingOneIs(loop: Loop) {
    let rom = boardROM(loop.program)
    let sleeper = Dimension(rom: rom), reference = Dimension(rom: rom)
    reference.sleepsInWaitLoops = false
    var state: UInt64 = 0x4E65_5854
    func random(_ limit: Int) -> Int {
        state ^= state >> 12; state ^= state << 25; state ^= state >> 27
        return Int((state &* 0x2545_F491_4F6C_DD1D) >> 33) % limit
    }
    var slept = 0
    /// Instructions passed over before the processor's last reset, which restarts its count.
    var passedBeforeReset = 0
    for step in 0..<250 {
        let nanoseconds = [random(700), random(20_000), random(3_000_000)][random(3)]
        sleeper.advance(nanoseconds: nanoseconds)
        reference.advance(nanoseconds: nanoseconds)
        if sleeper.idle { slept += 1 }
        sleeper.settle()
        #expect(sleeper.cpu.hasSameState(as: reference.cpu), "step \(step)")
        #expect(Int(sleeper.cpu.executed) + sleeper.idleInstructions - passedBeforeReset == Int(reference.cpu.executed), "step \(step)")
        #expect(sleeper.board.csr0 == reference.board.csr0 && sleeper.board.interruptRequest == reference.board.interruptRequest)
        #expect(sleeper.board.longRead(at: 0xF800_0000) == reference.board.longRead(at: 0xF800_0000))
        // What the host does: a word the loop reads, the processor's reset, a register.
        switch random(12) {
        case 0:
            let word = UInt32(random(1000))
            for board in [sleeper, reference] { board.board.writeLong(word, at: 0xF800_0104) }
        case 1 where random(20) == 0:
            for board in [sleeper, reference] { board.board.writeLong(1, at: 0xFF80_0000) }
            passedBeforeReset = sleeper.idleInstructions
        case 2:
            for board in [sleeper, reference] { board.board.writeByte(1, at: 0xFF20_0000) }
        default: break
        }
    }
    // The comparison is of something: interrupts came, and the loops that can be slept through were.
    #expect(reference.board.longRead(at: 0xF800_0000) > 1)
    #expect(reference.idleInstructions == 0)
    if loop.counts { #expect(slept == 0) } else {
        #expect(slept > 125 && sleeper.idleInstructions > 5 * Int(sleeper.cpu.executed))
    }
}

/// The host's write ends its batch, so the time then owed lies before the write: the i860 is
/// still asleep in it, and awake from the next on.
@Test func aHostWriteWakesTheBoardAfterTheTimeBeforeIt() {
    let board = Dimension(rom: boardROM(Loop(fillers: 5).program))
    for _ in 0..<20 { board.advance(nanoseconds: 100_000) }
    #expect(board.idle)
    board.hostWillWrite()
    let executed = board.cpu.executed, idle = board.idleInstructions
    board.board.writeLong(7, at: 0xF800_0104)
    #expect(board.advance(nanoseconds: 50_000) == 0)
    #expect(!board.idle && board.cpu.executed == executed && board.idleInstructions == idle + 2500 && board.cpu[r: 4] == 0)
    #expect(board.advance(nanoseconds: 2_000) > 0)
    #expect(board.cpu[r: 4] == 7)
}

/// A reset by the host is taken by the end of that time, not at the next.
@Test func aHostResetIsNotSleptThrough() {
    let board = Dimension(rom: boardROM(Loop(fillers: 5).program))
    for _ in 0..<20 { board.advance(nanoseconds: 100_000) }
    #expect(board.idle)
    board.hostWillWrite()
    board.board.writeLong(1, at: 0xFF80_0000)
    #expect(board.advance(nanoseconds: 50_000) == 0)
    #expect(!board.idle && !board.board.resetRequested && board.cpu.executed == 0 && board.cpu.pc == 0xFFFF_FF00)
}
