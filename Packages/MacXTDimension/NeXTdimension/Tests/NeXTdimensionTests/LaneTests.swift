import Foundation
import i860Xp
import Testing
import NeXTdimension

// The byte lanes between the board's memory and its i860 (CLEANROOM_II.md section 4.13,
// vectors 57–59): the wiring the i860Xp package's "Not from the manual" notes speak of, run here
// on the board itself with the processor that depends on it.

/// An EEPROM image whose reset code at $FFFFFF00 is `program`, least significant byte
/// first as the i860 fetches it in CS8 mode.
private func boardROM(_ program: [UInt32]) -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    for (index, word) in program.enumerated() {
        for byte in 0..<4 { rom[0x1FF00 + index * 4 + byte] = UInt8(truncatingIfNeeded: word >> UInt32(byte * 8)) }
    }
    return rom
}

// i860 encodings (Programmer's Reference Manual, Appendix B formats).
private let nop: UInt32 = 0xA000_0000
private let loop: UInt32 = 0x1A << 26 | 0x03FF_FFFF            // br to itself
private func imm(_ opcode: UInt32, _ value: UInt32, _ src2: UInt32, _ dest: UInt32) -> UInt32 {
    opcode << 26 | src2 << 21 | dest << 16 | value & 0xFFFF
}
private func split(_ opcode: UInt32, _ value: UInt32, _ src1: UInt32, _ src2: UInt32, low: UInt32 = 0) -> UInt32 {
    opcode << 26 | src2 << 21 | (value >> 11 & 0x1F) << 16 | src1 << 11 | value & 0x7FF | low
}
private func orh(_ value: UInt32, _ src: UInt32, _ dest: UInt32) -> UInt32 { imm(0x3B, value, src, dest) }
private func or(_ value: UInt32, _ src: UInt32, _ dest: UInt32) -> UInt32 { imm(0x39, value, src, dest) }
private func loadByte(_ offset: UInt32, _ base: UInt32, _ dest: UInt32) -> UInt32 { imm(0x01, offset, base, dest) }
private func loadShort(_ offset: UInt32, _ base: UInt32, _ dest: UInt32) -> UInt32 { imm(0x05, offset & ~1, base, dest) }
private func loadLong(_ offset: UInt32, _ base: UInt32, _ dest: UInt32) -> UInt32 { imm(0x05, offset & ~3 | 1, base, dest) }
private func storeByte(_ src: UInt32, _ offset: UInt32, _ base: UInt32) -> UInt32 { split(0x03, offset, src, base) }
private func storeLong(_ src: UInt32, _ offset: UInt32, _ base: UInt32) -> UInt32 { split(0x07, offset & ~3, src, base, low: 1) }
private func loadDouble(_ offset: UInt32, _ base: UInt32, _ fdest: UInt32) -> UInt32 { imm(0x09, offset & ~7, base, fdest) }
private func storeDouble(_ fsrc: UInt32, _ offset: UInt32, _ base: UInt32) -> UInt32 { imm(0x0B, offset & ~7, base, fsrc) }
private func storeControl(_ src: UInt32, _ register: UInt32) -> UInt32 { 0x0E << 26 | register << 21 | src << 11 }
private func branchIndirect(_ src: UInt32) -> UInt32 { 0x10 << 26 | src << 11 }
private let dirbase: UInt32 = 2

/// A board and its processor out of reset; `instructions` are run.
private func run(_ program: [UInt32], instructions: Int = 64,
                 preparing prepare: (inout DimensionBoard) -> Void = { _ in }) -> (i860Xp, DimensionBoard) {
    var board = DimensionBoard(rom: boardROM(program))
    prepare(&board)
    var cpu = i860Xp()
    cpu.reset()
    var left = instructions
    while left > 0, !cpu.stopped { left -= max(1, cpu.run(memory: &board, instructions: left)) }
    return (cpu, board)
}

@Test func dataLanesAreReversedWithinEightBytes() {
    // The host stores bytes $10…$17 at the board's addresses $F8000000…7.
    var (cpu, board) = run([
        orh(0xF800, 0, 1),
        loadLong(0, 1, 2), loadLong(4, 1, 3),
        loadByte(0, 1, 4), loadByte(7, 1, 5), loadShort(2, 1, 6),
        storeLong(2, 8, 1), storeByte(4, 17, 1),
        loadDouble(0, 1, 2), storeDouble(2, 24, 1),
        loop, nop
    ]) { board in
        board.writeLong(0x1011_1213, at: 0xF800_0000)
        board.writeLong(0x1415_1617, at: 0xF800_0004)
    }
    // The little-endian processor's byte 0 is the board's byte 7.
    #expect(cpu[r: 2] == 0x1415_1617 && cpu[r: 3] == 0x1011_1213)
    #expect(cpu[r: 4] == 0x17 && cpu[r: 5] == 0x10 && cpu[r: 6] == 0x1415)
    // Stores go the same way: the long at 8 is the board's long at 12, the byte at 17 its byte at 22.
    #expect(board.longRead(at: 0xF800_000C) == 0x1415_1617 && board.longRead(at: 0xF800_0008) == 0)
    #expect(board.readByte(at: 0xF800_0016) == 0x17 && board.readByte(at: 0xF800_0011) == 0)
    // A 64-bit operand: its low word is the board's upper long; copied, the eight bytes are the same.
    #expect(cpu[f: 2] == 0x1415_1617 && cpu[f: 3] == 0x1011_1213)
    #expect(board.longRead(at: 0xF800_0018) == 0x1011_1213 && board.longRead(at: 0xF800_001C) == 0x1415_1617)
}

@Test func instructionsLieInTheOtherHalfOfTheirEightBytes() {
    // The ROM leaves CS8 in the delay slot of a jump into main memory. The host has stored
    // the instruction for processor address X at the board's address X XOR 4.
    let (cpu, _) = run([
        orh(0xF800, 0, 1), or(0x1000, 1, 1),
        branchIndirect(1), storeControl(0, dirbase)
    ]) { board in
        board.writeLong(orh(0x1234, 0, 5), at: 0xF800_1004)     // $F8001000
        board.writeLong(or(0x5678, 5, 5), at: 0xF800_1000)      // $F8001004
        board.writeLong(loop, at: 0xF800_100C)                  // $F8001008
        board.writeLong(nop, at: 0xF800_1008)                   // $F800100C
    }
    #expect(cpu[.dirbase] & 0x80 == 0)
    #expect(cpu[r: 5] == 0x1234_5678 && cpu.pc & 0xFFFF_FFF0 == 0xF800_1000)
}

@Test func pageTableEntriesLieInTheOtherHalfToo() {
    // Directory at $F8002000, one page table at $F8003000: the code's page maps to itself and
    // $F8010000 maps to $F8004000. Every entry is stored by the host at its address XOR 4.
    let present: UInt32 = 0x01, writable: UInt32 = 0x02, accessed: UInt32 = 0x20
    let dataEntry: UInt32 = (0xF800_3000 + 0x010 * 4) ^ 4
    var (cpu, board) = run([
        orh(0xF800, 0, 1), or(0x1000, 1, 1),
        branchIndirect(1), storeControl(0, dirbase)
    ]) { board in
        board.writeLong(0xF800_3000 | present | writable | accessed, at: (0xF800_2000 + 0x3E0 * 4) ^ 4)
        board.writeLong(0xF800_1000 | present | writable | accessed, at: (0xF800_3000 + 0x001 * 4) ^ 4)
        board.writeLong(0xF800_4000 | present | writable, at: (0xF800_3000 + 0x010 * 4) ^ 4)
        board.writeLong(0xCAFE_F00D, at: 0xF800_4004)
        // $F8001000: dirbase := $F8002001 (paging on); r8 := the long at $F8010000.
        let program = [orh(0xF800, 0, 6), or(0x2001, 6, 6), storeControl(6, dirbase), nop,
                       orh(0xF801, 0, 7), loadLong(0, 7, 8), loop, nop]
        for (index, word) in program.enumerated() { board.writeLong(word, at: (0xF800_1000 + UInt32(index) * 4) ^ 4) }
    }
    #expect(cpu[.dirbase] == 0xF800_2001)
    #expect(cpu[r: 8] == 0xCAFE_F00D)
    // The processor marked the page accessed, in the same place.
    let marked: UInt32 = 0xF800_4000 | present | writable | accessed
    #expect(board.longRead(at: dataEntry) == marked)
    #expect(board.longRead(at: dataEntry ^ 4) == 0)
}
