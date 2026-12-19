import Testing
import NeXTInterfaceChip

// The chip against NeXT's NextBus Interface Chip Specification, and as NeXT's ROM and kernel
// use it (CLEANROOM_SPEC.md, Part 4).

private extension InterfaceChip {
    mutating func writeBoardLong(_ value: UInt32, at offset: UInt32) {
        for lane: UInt32 in 0..<4 { setBoardByte(UInt8(truncatingIfNeeded: value >> ((3 - lane) * 8)), offset + lane) }
    }
    func slotLong(_ register: UInt32) -> UInt32 {
        (0..<4).reduce(0) { $0 << 8 | UInt32(slotByte(register + $1)) }
    }
}

@Test func twoWordsOnTheBoardsBus() {
    #expect(InterfaceChip.boardRegister(0x0202_0000) == 0)
    #expect(InterfaceChip.boardRegister(0x0202_0007) == 7)
    for device: UInt32 in [0x0201_FFFF, 0x0202_0008, 0x0202_FFFF, 0x0203_0000, 0, 0xF0FF_FFE8] {
        #expect(InterfaceChip.boardRegister(device) == nil)
    }
}

// "At power up, [Store Forward] is enabled (set to 1)." The ROM and the kernel write the ID
// with its VALID bit and then the Control register with Store Forward.
@Test func theControlAndIDRegistersAsTheROMWritesThem() {
    var chip = InterfaceChip()
    #expect(chip.control == 0x0800_0000 && chip.identity == 0)
    #expect((0..<4).map { chip.boardByte($0) } == [0x08, 0, 0, 0])
    chip.writeBoardLong(0x8000_0000, at: 4)
    chip.writeBoardLong(0x0800_0000, at: 0)
    #expect(chip.identity == 0x8000_0000 && chip.control == 0x0800_0000)
    // The ID register "can only be written to by local bus devices".
    #expect((4..<8).allSatisfy { chip.boardByte($0) == nil })
    // IGNSID0 and STFWD are kept; RMCOL is the chip's to set and reads 0; there are no others.
    chip.writeBoardLong(0xFFFF_FFFF, at: 0)
    #expect(chip.control == 0x1800_0000)
    chip.writeBoardLong(0, at: 0)
    #expect(chip.control == 0)
    chip.setBoardByte(0x10, 0)
    #expect((0..<4).map { chip.boardByte($0) } == [0x10, 0, 0, 0])
}

// Figure 4-3: over the NextBus each byte of the ID is byte 0 of a word of its own, the most
// significant at $FsFFFFF0. NeXT's software reads the long at $F0FFFFF0 to see whether the
// chip is there.
@Test func theIDInTheSlotSpace() {
    var chip = InterfaceChip()
    #expect(chip.slotLong(0x10) == 0)
    chip.writeBoardLong(0x8765_4321, at: 4)
    #expect([0x10, 0x14, 0x18, 0x1C].map { chip.slotLong($0) } == [0x8700_0000, 0x6500_0000, 0x4300_0000, 0x2100_0000])
    // "The ID register contents can only be read over the NextBus."
    for register: UInt32 in 0x10..<0x20 { chip.setSlotByte(0xFF, register) }
    #expect(chip.identity == 0x8765_4321)
}

@Test func theInterruptAndItsMask() {
    var chip = InterfaceChip()
    // The CPU board asks the NextBus for no interrupt.
    #expect(chip.slotLong(0x08) == 0 && chip.slotLong(0x0C) == 0)
    chip.setSlotByte(0x80, 0x0C)
    #expect(chip.maskBit && chip.slotLong(0x0C) == 0x8000_0000)
    chip.setSlotByte(0xFF, 0x08)                // the Interrupt register is only read
    chip.setSlotByte(0xFF, 0x0D)                // the mask is one bit of its word's first byte
    #expect(chip.slotLong(0x08) == 0 && chip.slotLong(0x0C) == 0x8000_0000)
    chip.setSlotByte(0x7F, 0x0C)
    #expect(!chip.maskBit && chip.slotLong(0x0C) == 0)
}

@Test func whereTheNextBusIs() {
    // Board spaces of the slots a NeXTcube's backplane has beside the processor's, and the
    // slot space.
    for address: UInt32 in [0x2000_0000, 0x2D00_0000, 0x4000_0000, 0x7FFF_FFFF, 0xF000_0000, 0xF2FF_FFF0, 0xFFFF_FFFF] {
        #expect(InterfaceChip.isNextBus(address))
    }
    for address: UInt32 in [0, 0x0202_0000, 0x1FFF_FFFF, 0x8000_0000, 0xEFFF_FFFF] {
        #expect(!InterfaceChip.isNextBus(address))
    }
    // The chip's registers: the last 24 bytes of slot 0's slot space.
    #expect(InterfaceChip.slotRegister(0xF0FF_FFE8) == 0x08)
    #expect(InterfaceChip.slotRegister(0xF0FF_FFEC) == 0x0C)
    #expect(InterfaceChip.slotRegister(0xF0FF_FFF0) == 0x10)
    #expect(InterfaceChip.slotRegister(0xF0FF_FFFF) == 0x1F)
    for address: UInt32 in [0xF0FF_FFE7, 0xF000_0000, 0xF2FF_FFF0, 0xFFFF_FFFC, 0x2000_0000] {
        #expect(InterfaceChip.slotRegister(address) == nil)
    }
}
