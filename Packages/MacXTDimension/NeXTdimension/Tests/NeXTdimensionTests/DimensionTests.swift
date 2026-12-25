import Foundation
import i860Xp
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
    var board = DimensionBoard(rom: boardROM(), slot: 2, banks: [16, 16, 0, 16])
    // Four banks of 16 MiB at $F8000000; the i860 reaches the board at $Fxxxxxxx and where
    // its slot lies on the NextBus, and nowhere else.
    board.writeLong(0x1234_5678, at: 0xF800_0010)
    #expect(board.longRead(at: 0x2800_0010) == 0x1234_5678)
    #expect(board.longRead(at: 0x0800_0010) == 0 && board.longRead(at: 0x4800_0010) == 0)
    board.writeLong(.max, at: 0x6800_0010)
    #expect(board.longRead(at: 0xF800_0010) == 0x1234_5678)
    #expect(board.readWord(at: 0xF800_0012) == 0x5678 && board.readByte(at: 0xF800_0011) == 0x34)
    board.writeLong(0xAABB_CCDD, at: 0xF900_0000)
    #expect(board.longRead(at: 0xF900_0000) == 0xAABB_CCDD && board.longRead(at: 0xF940_0000) == 0)
    board.writeLong(0x0102_0304, at: 0xF8FF_FFFC)
    #expect(board.longRead(at: 0xF8FF_FFFC) == 0x0102_0304 && board.longRead(at: 0xF83F_FFFC) == 0)
    // An empty bank reads zero.
    board.writeLong(.max, at: 0xFA00_0000)
    #expect(board.longRead(at: 0xFA00_0000) == 0 && board.readByte(at: 0xFA12_3456) == 0)
    board.writeWord(0xBEEF, at: 0xFBFF_FFFE)
    #expect(board.longRead(at: 0xFBFF_FFFC) == 0x0000_BEEF)
    // 4 MiB of video memory, repeating through 16 MiB: the ROM tests it at $FE800000.
    board.writeLong(0x1122_3344, at: 0xFE80_0000)
    board.writeByte(0x99, at: 0xFE3F_FFFF)
    #expect(board.longRead(at: 0xFE00_0000) == 0x1122_3344 && board.readByte(at: 0xFEBF_FFFF) == 0x99)
    #expect(board.longRead(at: 0xFE40_0000) == 0x1122_3344 && board.vramWrites == 2)
    // 512 bytes of memory at $FF000000, and nothing between the devices.
    board.writeLong(0xCAFE_F00D, at: 0xFF00_01FC)
    #expect(board.longRead(at: 0xFF00_01FC) == 0xCAFE_F00D && board.readWord(at: 0xFF00_01FE) == 0xF00D)
    board.writeLong(0xFF00_01E8, at: 0xFF00_0000)
    #expect(board.longRead(at: 0xFF00_0000) == 0xFF00_01E8)
    board.writeLong(.max, at: 0xFF40_0000)
    #expect(board.longRead(at: 0xFF40_0000) == 0 && board.longRead(at: 0xFC00_0000) == 0 && board.longRead(at: 0xF000_0000) == 0)
}

@Test func dimensionROMIsFetchedByteWideAndNotOtherwise() {
    var board = DimensionBoard(rom: boardROM())
    // Every byte in CS8 mode, in the last megabyte, 128 KiB again and again.
    #expect(board.readBootByte(at: 0xFFFE_0005) == 0x05 && board.readBootByte(at: 0xFFFF_FF12) == 0x12)
    #expect(board.readBootByte(at: 0xFFF0_0005) == 0x05 && board.readBootByte(at: 0xF800_0000) == 0)
    // No guest reads it any other way, or writes it.
    #expect(board.readByte(at: 0xFFF0_0004) == 0 && board.longRead(at: 0xFFFE_0008) == 0)
    board.writeByte(0x90, at: 0xFFF0_0000)
    board.writeLong(0x5A00_0000, at: 0xFFF0_0040)
    #expect(board.readByte(at: 0xFFF0_0000) == 0 && board.readBootByte(at: 0xFFFE_0010) == 0x10)
    // A short image is filled with zeros.
    var short = DimensionBoard(rom: Data([1, 2, 3]))
    #expect(short.readBootByte(at: 0xFFFE_0002) == 3 && short.readBootByte(at: 0xFFFF_FFFF) == 0)
}

@Test func dimensionControlRegisters() {
    var board = DimensionBoard(rom: boardROM(), slot: 2)
    #expect(board.longRead(at: 0xFF80_0000) == 0 && board.longRead(at: 0xFF80_0010) == 0)
    #expect(board.longRead(at: 0xFF80_0030) == 0x12) // memory controller step 1, slot 2
    #expect(DimensionBoard(rom: boardROM(), slot: 4).csr0 == 0)
    var other = DimensionBoard(rom: boardROM(), slot: 4)
    #expect(other.longRead(at: 0xFF80_0030) == 0x14)
    // A narrower read has the bytes of the long it addresses; only a long is written.
    #expect(board.readWord(at: 0xFF80_0030) == 0 && board.readWord(at: 0xFF80_0032) == 0x12 && board.readByte(at: 0xFF80_0033) == 0x12)
    board.writeWord(0xFFFF, at: 0xFF80_0000)
    board.writeLong(0x55, at: 0xFF80_0030)
    #expect(board.longRead(at: 0xFF80_0000) == 0 && board.longRead(at: 0xFF80_0030) == 0x12)
    // The i860's INT pin: the host's interrupt with its enable, the blanking's with its.
    for (value, pin): (UInt32, Bool) in [(0x08, false), (0x0C, true), (0x04, false), (0x80, false), (0xC0, true),
                                         (0x40, false), (0x48, false), (0x84, false), (0x9054, false), (0x905C, true),
                                         (0x20, false), (0x30, false), (0x400, false), (0x600, false)] {
        board.writeLong(value, at: 0xFF80_0000)
        #expect(board.interruptRequest == pin, "csr0 \(value)")
        #expect(board.longRead(at: 0xFF80_0000) == value)
    }
    // The reset bit asks for a reset and does not stay: NeXT's driver writes 1.
    board.writeLong(0x1001, at: 0xFF80_0000)
    #expect(board.resetRequested && board.needsAttention && board.longRead(at: 0xFF80_0000) == 0x1000)
    board.resetRequested = false
    board.writeLong(1, at: 0xFF80_0000)
    #expect(board.resetRequested && board.csr0 == 0)
    // Register 1 bit 0 is the board's interrupt to the host; the host clears it.
    board.writeLong(1, at: 0xFF80_0010)
    #expect(board.longRead(at: 0xFF80_0010) == 1 && board.nbicRead(0xFFFF_FFE8) == 0x80 && !board.ndIRQ)
    board.nbicWrite(0x80, 0xFFFF_FFEC)
    #expect(board.ndIRQ)
    board.writeLong(0, at: 0xFF80_0010)
    #expect(board.nbicRead(0xFFFF_FFE8) == 0 && !board.ndIRQ)
    // The picture is shown while bit 0 of the register at $2000 is set.
    #expect(!board.displayEnabled)
    board.writeLong(1, at: 0xFF80_2000)
    #expect(board.displayEnabled && board.longRead(at: 0xFF80_2000) == 1 && board.vramControl == 1)
    // What the ROM writes and nothing needs back.
    board.writeLong(0, at: 0xFF80_1000)
    board.writeLong(1, at: 0xFF80_3000)
    #expect(board.longRead(at: 0xFF80_1000) == 0 && board.longRead(at: 0xFF80_3000) == 0)
    #expect(board.longRead(at: 0xFF80_0020) == 0 && board.longRead(at: 0xFF80_10D0) == 0 && board.longRead(at: 0xFF80_4000) == 0)
    // The host's reset.
    board.writeLong(0x9054, at: 0xFF80_0000)
    board.writeLong(1, at: 0xFF80_0010)
    board.resetRegisters()
    #expect(board.csr0 == 0 && board.longRead(at: 0xFF80_0010) == 0 && !board.displayEnabled && !board.ndIRQ && !board.resetRequested)
    #expect(board.nbicRead(0xFFFF_FFEC) == 0)
}

@Test func dimensionBlankingSetsItsLevelAndItsInterrupt() {
    var board = DimensionBoard(rom: boardROM())
    board.displayBlank(true)
    #expect(board.csr0 == 0x180 && !board.interruptRequest)
    board.displayBlank(false)
    #expect(board.csr0 == 0x080)
    // As the kernel runs: enabled, taken, cleared by writing the bit as 0.
    board.writeLong(0x9054, at: 0xFF80_0000)
    board.displayBlank(true)
    #expect(board.csr0 == 0x91D4 && board.interruptRequest)
    board.writeLong(0x9154, at: 0xFF80_0000)
    #expect(!board.interruptRequest)
    board.displayBlank(false)
    #expect(board.csr0 == 0x9054)
    // Whether the display is in its blanking is not for the writer to say.
    board.displayBlank(true)
    board.writeLong(0x9054, at: 0xFF80_0000)
    #expect(board.csr0 == 0x9154 && board.readByte(at: 0xFF80_0002) == 0x91)
    board.displayBlank(false)
    board.writeLong(0x9154, at: 0xFF80_0000)
    #expect(board.csr0 == 0x9054)
    // Only a change the i860 has looked for counts as activity.
    let before = board.activity
    board.displayBlank(true)
    #expect(board.activity == before)
    _ = board.longRead(at: 0xFF80_0000)
    board.displayBlank(false)
    #expect(board.activity == before + 1)
}

@Test func dimensionDataPathTakesWhatItIsSentAndRAMDACAnswers() {
    var board = DimensionBoard(rom: boardROM())
    // The ROM's writes: nothing of them is needed back, and the bus is never busy.
    for (value, address): (UInt32, UInt32) in [(4, 0xFF00_0300), (4, 0xFF00_033C), (0x91, 0xFF00_0340), (0xFF, 0xFF00_0344),
                                               (0x0A, 0xFF00_0348), (0xA000_E000, 0xFF00_0360), (0xA000_0034, 0xFF00_0364)] {
        board.writeLong(value, at: address)
        #expect(board.longRead(at: address) == 0)
        #expect(board.longRead(at: 0xFF00_0360) == 0)
    }
    #expect(board.longRead(at: 0xFF00_0350) == 0 && board.longRead(at: 0xFF00_0200) == 0)
    // The Bt463's four registers, each the byte at its address: address low, high, registers, palette.
    board.writeByte(0x00, at: 0xFF20_0000)
    board.writeByte(0x01, at: 0xFF20_0004)          // address $100: the first cursor colour
    for byte: UInt8 in [0x12, 0x34, 0x56] { board.writeByte(byte, at: 0xFF20_0008) }
    board.writeByte(0x00, at: 0xFF20_0000)
    #expect(board.readByte(at: 0xFF20_0008) == 0x12 && board.readByte(at: 0xFF20_0000) == 0x00)
    #expect(board.readByte(at: 0xFF20_0009) == 0 && board.readByte(at: 0xFF20_0010) == 0)
}

@Test func dimensionSlotChipRegisters() {
    var board = DimensionBoard(rom: boardROM())
    // The ID register, a byte to a long word, most significant first: valid, NeXT, board 1.
    #expect((0xFFFF_FFF0...0xFFFF_FFFF).map { board.nbicRead($0) } == [0xC0, 0, 0, 0, 0x00, 0, 0, 0, 0x00, 0, 0, 0, 0x01, 0, 0, 0])
    #expect(DimensionBoard.nbicID == 0xC000_0001)
    // Interrupt and Interrupt Mask: bit 7 of the first byte of each.
    #expect((0xFFFF_FFE8...0xFFFF_FFEF).map { board.nbicRead($0) } == [0, 0, 0, 0, 0, 0, 0, 0])
    board.nbicWrite(0x80, 0xFFFF_FFEC)
    for register: UInt32 in [0xFFFF_FFED, 0xFFFF_FFEE, 0xFFFF_FFEF] { board.nbicWrite(0, register) } // as the driver writes the long
    #expect(board.nbicRead(0xFFFF_FFEC) == 0x80 && board.nbicRead(0xFFFF_FFED) == 0)
    board.nbicWrite(0x7F, 0xFFFF_FFEC)
    #expect(board.nbicRead(0xFFFF_FFEC) == 0)
    // The Interrupt and ID registers are read only.
    for register: UInt32 in [0xFFFF_FFE8, 0xFFFF_FFEB, 0xFFFF_FFF0, 0xFFFF_FFFC] { board.nbicWrite(0xFF, register) }
    #expect(board.nbicRead(0xFFFF_FFE8) == 0 && board.nbicRead(0xFFFF_FFF0) == 0xC0 && board.nbicRead(0xFFFF_FFFC) == 0x01)
    #expect(board.nbicRead(0xFFFF_FFEC) == 0)
}

@Test func boardKeepsTimeWithTheHost() throws {
    let board = Dimension(rom: boardROM([branch(-1), nop]))
    // 50 instructions a microsecond; 68 pictures a second, the last millisecond of each blank.
    #expect(Dimension.framePeriod == 14_705_882 && Dimension.blankDuration == 1_000_000)
    #expect(board.nanosecondsToRetrace == 13_705_882)
    board.advance(nanoseconds: 999_000)
    #expect(board.board.csr0 == 0)
    #expect(board.cpu.executed + UInt64(board.idleInstructions) >= 49_940 && board.cpu.executed + UInt64(board.idleInstructions) <= 49_960)
    board.advance(nanoseconds: 12_706_000)
    #expect(board.board.csr0 == 0)
    board.advance(nanoseconds: 1_000)
    #expect(board.board.csr0 == 0x180) // blanking, interrupt flagged
    board.advance(nanoseconds: 999_000)
    #expect(board.board.csr0 == 0x180 && board.nanosecondsToRetrace == 882)
    board.advance(nanoseconds: 1_000)
    #expect(board.board.csr0 == 0x080 && board.nanosecondsToRetrace == 13_705_882 - 118)
    board.advance(nanoseconds: 14_705_882)
    #expect(board.board.csr0 == 0x080) // the next picture, past its blanking
    // The waiting loop is passed over, until the INT pin changes.
    let executed = board.cpu.executed
    #expect(board.idleInstructions > 400_000)
    board.advance(nanoseconds: 10_000_000)
    #expect(board.cpu.executed == executed)
    board.board.writeLong(board.board.csr0 | 0x40, at: 0xFF80_0000) // enable the blanking interrupt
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

