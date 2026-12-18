import Testing
import NeXTInterfaceChip

@Test func chipAnswersIn64KiBOfBoardSpace() {
    for device: UInt32 in [0x0202_0000, 0x0202_0007, 0x0202_FFFF] { #expect(InterfaceChip.holds(device)) }
    for device: UInt32 in [0x0201_FFFF, 0x0203_0000, 0, 0xF0FF_FFE8] { #expect(!InterfaceChip.holds(device)) }
}

@Test func controlReadsBackByLaneAndTheIdentityIsWriteOnlyInBoardSpace() {
    var chip = InterfaceChip()
    #expect((0..<4).map { chip.boardByte($0) } == [0, 0, 0, 0])
    for (offset, byte) in [(UInt32(0), UInt8(0x12)), (1, 0x34), (2, 0x56), (3, 0x78)] {
        let taken = chip.setBoardByte(byte, offset)
        #expect(taken)
    }
    #expect(chip.control == 0x1234_5678)
    _ = chip.setBoardByte(0xAB, 2)
    #expect((0..<4).map { chip.boardByte($0) } == [0x12, 0x34, 0xAB, 0x78])
    for (offset, byte) in [(UInt32(4), UInt8(0x87)), (5, 0x65), (6, 0x43), (7, 0x21)] {
        let taken = chip.setBoardByte(byte, offset)
        #expect(taken && chip.boardByte(offset) == nil)
    }
    #expect(chip.identity == 0x8765_4321 && chip.control == 0x1234_AB78)
    // Nothing else in the 64 KiB answers.
    for offset: UInt32 in [8, 9, 0x100, 0xFFFF] {
        let taken = chip.setBoardByte(0xFF, offset)
        #expect(!taken && chip.boardByte(offset) == nil)
    }
    #expect(chip.identity == 0x8765_4321 && chip.control == 0x1234_AB78)
}

@Test func slotRegistersShowTheMaskAndTheIdentityABytePerLong() {
    var chip = InterfaceChip()
    for offset: UInt32 in 4..<8 { _ = chip.setBoardByte([0x87, 0x65, 0x43, 0x21][Int(offset) - 4], offset) }
    #expect([16, 20, 24, 28].map { chip.slotByte($0) } == [0x87, 0x65, 0x43, 0x21])
    // Only the first byte of each long holds anything; the interrupt status reads clear.
    #expect([8, 9, 10, 11, 13, 14, 15, 17, 18, 19, 21, 25, 29, 30, 31].allSatisfy { chip.slotByte($0) == 0 })
    let maskTaken = chip.setSlotByte(0x80, 12)
    #expect(maskTaken && chip.slotByte(12) == 0x80 && chip.irqMask == 0x80)
    // The rest of the mask's long takes writes and keeps nothing.
    for register in [13, 14, 15] {
        let taken = chip.setSlotByte(0x55, register)
        #expect(taken && chip.slotByte(register) == 0)
    }
    // The interrupt status and the identity cannot be written here.
    for register in [8, 9, 11, 16, 20, 24, 28, 31] {
        let taken = chip.setSlotByte(0xFF, register)
        #expect(!taken)
    }
    #expect([16, 20, 24, 28].map { chip.slotByte($0) } == [0x87, 0x65, 0x43, 0x21])
    // A reset is a new chip.
    chip = InterfaceChip()
    #expect(chip.control == 0 && chip.identity == 0 && chip.irqMask == 0)
}

@Test func slotRegistersAreTheTop24BytesOfSlot0() {
    // Not NextBus space at all.
    for address: UInt32 in [0, 0x0202_0000, 0x1FFF_FFFF, 0x8000_0000, 0xEFFF_FFFF] {
        #expect(InterfaceChip.slotRegister(at: address) == nil)
    }
    // Slot 0's registers.
    #expect(InterfaceChip.slotRegister(at: 0xF0FF_FFE8) == .some(8))
    #expect(InterfaceChip.slotRegister(at: 0xF0FF_FFEC) == .some(12))
    #expect(InterfaceChip.slotRegister(at: 0xF0FF_FFF0) == .some(16))
    #expect(InterfaceChip.slotRegister(at: 0xF0FF_FFFF) == .some(31))
    // NextBus space where no register is: board spaces 2-7, other slots, the rest of slot 0.
    for address: UInt32 in [0x2000_0000, 0x7FFF_FFFF, 0xF000_0000, 0xF0FF_FFE7, 0xF2FF_FFF0, 0xFFFF_FFFC] {
        #expect(InterfaceChip.slotRegister(at: address) == .some(nil))
    }
}
