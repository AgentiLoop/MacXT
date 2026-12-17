import Foundation
import I860
import Testing
import NeXTdimension

/// An EEPROM image whose reset code at $FFFFFF00 is `program`, least significant byte
/// first as the i860 fetches it in CS8 mode, and whose other bytes are their offset.
private func boardROM(_ program: [UInt32] = []) -> Data {
    var rom = Data((0..<128 * 1024).map { UInt8(truncatingIfNeeded: $0) })
    for (index, word) in program.enumerated() {
        for byte in 0..<4 { rom[0x1FF00 + index * 4 + byte] = UInt8(truncatingIfNeeded: word >> UInt32(byte * 8)) }
    }
    return rom
}

// i860 encodings used below.
private let nop: UInt32 = 0xA000_0000
private func orh(_ value: UInt32, _ src: UInt32, _ dest: UInt32) -> UInt32 { 0x3B << 26 | src << 21 | dest << 16 | value }
private func or(_ value: UInt32, _ src: UInt32, _ dest: UInt32) -> UInt32 { 0x39 << 26 | src << 21 | dest << 16 | value }
private func addu(_ value: UInt32, _ src: UInt32, _ dest: UInt32) -> UInt32 { 0x21 << 26 | src << 21 | dest << 16 | value }
private func loadLong(_ offset: UInt32, _ base: UInt32, _ dest: UInt32) -> UInt32 { 0x05 << 26 | base << 21 | dest << 16 | offset | 1 }
private func storeLong(_ src: UInt32, _ offset: UInt32, _ base: UInt32) -> UInt32 {
    0x07 << 26 | base << 21 | (offset >> 11) << 16 | src << 11 | offset & 0x7FF | 1
}
private func storeControl(_ src: UInt32, _ register: UInt32) -> UInt32 { 0x0E << 26 | register << 21 | src << 11 }
private func branch(_ offset: Int32) -> UInt32 { 0x1A << 26 | UInt32(bitPattern: offset) & 0x03FF_FFFF }

@Test func dimensionMemoryMap() {
    var board = DimensionBoard(rom: boardROM(), banks: [16, 4, 0, 4])
    // Main memory: the top four address bits do not matter; a 4 MiB bank repeats.
    board.writeLong(0x1234_5678, at: 0xF800_0010)
    #expect(board.readLong(at: 0x0800_0010) == 0x1234_5678 && board.readLong(at: 0x2800_0010) == 0x1234_5678)
    #expect(board.readWord(at: 0xF800_0012) == 0x5678 && board.readByte(at: 0xF800_0011) == 0x34)
    board.writeLong(0xAABB_CCDD, at: 0xF900_0000)
    #expect(board.readLong(at: 0xF940_0000) == 0xAABB_CCDD && board.readLong(at: 0xF9C0_0000) == 0xAABB_CCDD)
    #expect(board.readLong(at: 0xF800_0000) == 0) // not bank 0
    board.writeLong(0x0102_0304, at: 0xF8FF_FFFC)
    #expect(board.readLong(at: 0xF8FF_FFFC) == 0x0102_0304 && board.readLong(at: 0xF83F_FFFC) == 0)
    // An empty bank reads zero.
    board.writeLong(.max, at: 0xFA00_0000)
    #expect(board.readLong(at: 0xFA00_0000) == 0 && board.readByte(at: 0xFA12_3456) == 0)
    board.writeWord(0xBEEF, at: 0xFB00_0002)
    #expect(board.readLong(at: 0xFB40_0000) == 0x0000_BEEF)
    // 4 MiB of video memory, repeating through 16 MiB.
    board.writeLong(0x1122_3344, at: 0xFE00_0000)
    board.writeByte(0x99, at: 0xFE3F_FFFF)
    #expect(board.readLong(at: 0xFE40_0000) == 0x1122_3344 && board.readByte(at: 0xFEFF_FFFF) == 0x99)
    #expect(board.vramWrites == 2)
    // Dither memory, and nothing between the devices.
    board.writeLong(0xCAFE_F00D, at: 0xFF00_01FC)
    #expect(board.readLong(at: 0xFF00_01FC) == 0xCAFE_F00D && board.readWord(at: 0xFF00_01FE) == 0xF00D)
    board.writeLong(.max, at: 0xFF40_0000)
    #expect(board.readLong(at: 0xFF40_0000) == 0 && board.readLong(at: 0xFC00_0000) == 0 && board.readLong(at: 0xF000_0000) == 0)
}

@Test func dimensionEEPROM() {
    var board = DimensionBoard(rom: boardROM())
    // A byte every four addresses, on the top byte lane; every byte in CS8 mode.
    #expect(board.readByte(at: 0xFFF0_0004) == 0x01 && board.readByte(at: 0xFFF0_0007) == 0x01)
    #expect(board.readLong(at: 0xFFF0_0008) == 0x0200_0000 && board.readWord(at: 0xFFF0_000C) == 0x0300)
    #expect(board.readByte(at: 0xFFF8_0004) == 0x01) // 128 KiB repeating through the megabyte
    #expect(board.readBootByte(at: 0xFFFE_0005) == 0x05 && board.readBootByte(at: 0xFFFF_FF12) == 0x12)
    #expect(board.readBootByte(at: 0xF800_0000) == 0)
    // Intel 28F010: identify, program a byte and verify it, erase.
    board.writeByte(0x90, at: 0xFFF0_0000)
    #expect(board.readByte(at: 0xFFF0_0000) == 0x89 && board.readByte(at: 0xFFF0_0004) == 0xB4)
    board.writeByte(0x00, at: 0xFFF0_0000)
    #expect(board.readByte(at: 0xFFF0_0004) == 0x01)
    board.writeByte(0x40, at: 0xFFF0_0000)
    board.writeLong(0x5A00_0000, at: 0xFFF0_0040) // the data comes from the top lane
    #expect(board.readByte(at: 0xFFF0_0040) == 0x5A)
    board.writeByte(0xC0, at: 0xFFF0_0000)
    #expect(board.readByte(at: 0xFFF0_0000) == 0x5A && board.readByte(at: 0xFFF0_0004) == 0x01) // verify, then read mode
    board.writeByte(0x20, at: 0xFFF0_0000)
    board.writeByte(0x20, at: 0xFFF0_0000)
    board.writeByte(0xA0, at: 0xFFF0_0000)
    #expect(board.readByte(at: 0xFFF0_0040) == 0xFF && board.readBootByte(at: 0xFFFF_FF00) == 0xFF)
}

@Test func dimensionMemoryController() {
    var board = DimensionBoard(rom: boardROM(), slot: 2)
    #expect(board.readLong(at: 0xFF80_0000) == 0x02) // CS8
    #expect(board.readLong(at: 0xFF80_0030) == 0x12) // slot 2, step 1
    #expect(board.readWord(at: 0xFF80_0030) == 0 && board.readByte(at: 0xFF80_0033) == 0) // longs only
    board.writeWord(0xFFFF, at: 0xFF80_0000)
    #expect(board.readLong(at: 0xFF80_0000) == 0x02)
    // An interrupt flag reaches the i860's INT pin only with the mask bit below it.
    for (value, pin): (UInt32, Bool) in [(0x08, false), (0x0C, true), (0x04, false), (0x20, false), (0x30, true),
                                         (0x80, false), (0xC0, true), (0x400, false), (0x600, true)] {
        board.writeLong(value, at: 0xFF80_0000)
        #expect(board.interruptRequest == pin, "csr0 \(value)")
    }
    // The reset bit asks for a reset and does not stay.
    board.writeLong(0x1001, at: 0xFF80_0000)
    #expect(board.resetRequested && board.needsAttention && board.readLong(at: 0xFF80_0000) == 0x1000)
    // The retrace flags.
    board.writeLong(0x40, at: 0xFF80_0000)
    board.displayBlank(true)
    #expect(board.csr0 == 0x1C0 && board.interruptRequest)
    board.displayBlank(false)
    #expect(board.csr0 == 0xC0)
    board.videoBlank(true)
    #expect(board.csr0 == 0xCC0)
    board.videoBlank(false)
    #expect(board.csr0 == 0x4C0)
    // CSR1 bit 0 is the board's interrupt to the host, masked in its NBIC.
    board.writeLong(1, at: 0xFF80_0010)
    #expect(board.nbicRead(0xFFFF_FFE8) == 0x80 && !board.hostInterruptPending)
    #expect(board.nbicWrite(0x80, 0xFFFF_FFEC) && board.hostInterruptPending)
    board.writeLong(0, at: 0xFF80_0010)
    #expect(board.nbicRead(0xFFFF_FFE8) == 0 && !board.hostInterruptPending)
    // The other registers store longs; $10B0 and $10D0 are one register.
    for (index, offset) in stride(from: UInt32(0x1000), through: 0x10F0, by: 0x10).enumerated() {
        board.writeLong(UInt32(index) * 0x1111, at: 0xFF80_0000 + offset)
    }
    #expect(board.readLong(at: 0xFF80_1010) == 0x1111 && board.readLong(at: 0xFF80_10F0) == 0xFFFF)
    #expect(board.readLong(at: 0xFF80_10B0) == 0xDDDD && board.readLong(at: 0xFF80_10D0) == 0xDDDD)
    board.writeLong(5, at: 0xFF80_2000)
    board.writeLong(1, at: 0xFF80_3000)
    #expect(board.displayEnabled && board.readLong(at: 0xFF80_2000) == 5 && board.readLong(at: 0xFF80_3000) == 1)
    #expect(board.readLong(at: 0xFF80_0040) == 0)
}

@Test func dimensionDataPathAndRAMDAC() {
    var board = DimensionBoard(rom: boardROM())
    #expect(board.readLong(at: 0xFF00_0350) == 0xC && board.readLong(at: 0xFF00_0358) == 0xD)
    board.writeLong(0x91, at: 0xFF00_0340)
    board.writeLong(0x1234, at: 0xFF00_0344)
    #expect(board.readLong(at: 0xFF00_0340) == 0x91 && board.readLong(at: 0xFF00_0344) == 0x1234)
    board.writeLong(7, at: 0xFF00_0320)
    #expect(board.readLong(at: 0xFF00_0300) == 7 && board.readLong(at: 0xFF00_033C) == 7)
    // A byte sent on the IIC bus keeps it busy for ten polls.
    #expect(board.readLong(at: 0xFF00_0360) == 0)
    board.writeLong(0x8A02, at: 0xFF00_0360)
    for _ in 0..<10 { #expect(board.readLong(at: 0xFF00_0360) == 0x8000_0000) }
    #expect(board.readLong(at: 0xFF00_0360) == 0)
    // The Bt463 answers every fourth address: address low, high, registers, palette.
    board.writeByte(0x00, at: 0xFF20_0000)
    board.writeByte(0x02, at: 0xFF20_0004)
    #expect(board.readByte(at: 0xFF20_0008) == 0x2A) // ID register at $200
    board.writeLong(0x2000_0000, at: 0xFF20_0000)
    #expect(board.readLong(at: 0xFF20_0008) == 0x0A00_0000) // revision at $220
}

@Test func dimensionNBICRegisters() {
    var board = DimensionBoard(rom: boardROM())
    for register: UInt32 in 0xFFFF_FFE0..<0xFFFF_FFE8 { #expect(board.nbicRead(register) == nil) }
    #expect((0xFFFF_FFF0...0xFFFF_FFFF).map { board.nbicRead($0) } == [0xC0, 0, 0, 0, 0x00, 0, 0, 0, 0x00, 0, 0, 0, 0x01, 0, 0, 0])
    #expect(board.nbicRead(0xFFFF_FFE9) == 0 && board.nbicRead(0xFFFF_FFEC) == 0)
    #expect(board.nbicWrite(0xFF, 0xFFFF_FFEC) && board.nbicRead(0xFFFF_FFEC) == 0xFF)
    #expect(board.nbicWrite(1, 0xFFFF_FFED) && board.nbicWrite(1, 0xFFFF_FFEF))
    for register: UInt32 in [0xFFFF_FFE0, 0xFFFF_FFE8, 0xFFFF_FFEB, 0xFFFF_FFF0, 0xFFFF_FFFF] {
        let accepted = board.nbicWrite(0, register)
        #expect(!accepted)
    }
}

@Test func boardKeepsTimeWithTheHost() throws {
    let board = Dimension(rom: boardROM([branch(-1), nop]))
    // 33 instructions a microsecond; the display blanks every 1/68 s for half that time.
    board.advance(nanoseconds: 999_000)
    #expect(board.board.csr0 == 0x02)
    #expect(board.cpu.executed + UInt64(board.idleInstructions) >= 32_960 && board.cpu.executed + UInt64(board.idleInstructions) <= 32_972)
    board.advance(nanoseconds: 2_000)
    #expect(board.board.csr0 == 0x02) // the first event ends a blank
    board.advance(nanoseconds: 7_360_000)
    #expect(board.board.csr0 & 0x180 == 0x180) // display blanking, interrupt flagged
    board.advance(nanoseconds: 1_000_000)
    #expect(board.board.csr0 & 0xC00 == 0xC00) // video too, at 60 Hz
    board.advance(nanoseconds: 7_000_000)
    #expect(board.board.csr0 & 0x180 == 0x080)
    // The waiting loop is passed over, until the INT pin changes.
    let executed = board.cpu.executed
    #expect(board.idleInstructions > 400_000)
    board.advance(nanoseconds: 10_000_000)
    #expect(board.cpu.executed == executed)
    board.board.writeLong(board.board.csr0 | 0x40, at: 0xFF80_0000) // unmask the display interrupt
    board.advance(nanoseconds: 1_000_000)
    #expect(board.cpu.executed > executed && board.cpu[.epsr] & 0x0002_0000 != 0)
}

@Test func boardPicture() {
    var vram = [UInt8](repeating: 0, count: 4 << 20)
    // Rows of 1152 pixels, red first; the last 32 of a row are not shown.
    vram.replaceSubrange(0..<8, with: [0xFF, 0x80, 0x40, 0x00, 1, 2, 3, 4])
    let second = 1152 * 4
    vram.replaceSubrange(second - 4..<second + 4, with: [9, 9, 9, 9, 0x10, 0x20, 0x30, 0x40])
    let picture = DimensionBoard.rgba(vram: vram, enabled: true)
    #expect(picture.count == 1120 * 832 * 4)
    #expect(Array(picture[0..<8]) == [0xFF, 0x80, 0x40, 0xFF, 1, 2, 3, 0xFF])
    #expect(Array(picture[1120 * 4..<1120 * 4 + 4]) == [0x10, 0x20, 0x30, 0xFF])
    #expect(Array(picture[1119 * 4..<1120 * 4]) == [0, 0, 0, 0xFF])
    let blank = DimensionBoard.rgba(vram: vram, enabled: false)
    #expect(Array(blank[0..<4]) == [0, 0, 0, 0xFF])
}

