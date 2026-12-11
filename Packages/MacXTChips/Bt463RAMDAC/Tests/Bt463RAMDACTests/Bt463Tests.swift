import Testing
import Bt463RAMDAC

// Brooktree 1991 databook, Bt463 MPU interface, pp. 4-281–4-282.
@Test func bt463AddressCyclesAndPaletteBoundary() {
    var chip = Bt463()
    func address(_ chip: inout Bt463, _ value: Int) {
        chip.writeByte(UInt8(truncatingIfNeeded: value), register: 0)
        chip.writeByte(UInt8(truncatingIfNeeded: value >> 8), register: 1)
    }
    address(&chip, 0x20F)
    for byte: UInt8 in [1, 2, 3, 4, 5, 6] { chip.writeByte(byte, register: 3) }
    #expect(chip.readByte(0) == 0x11 && chip.readByte(1) == 2)
    address(&chip, 0x20F)
    #expect((0..<3).map { _ in chip.readByte(3) } == [1, 2, 3])
    #expect((0..<3).map { _ in chip.readByte(3) } == [0, 0, 0])
    address(&chip, 0xFFF)
    for _ in 0..<3 { chip.writeByte(0xFF, register: 3) }
    #expect(chip.readByte(0) == 0 && chip.readByte(1) == 0)
    address(&chip, 0)
    for byte: UInt8 in [11, 22, 33] { chip.writeByte(byte, register: 3) }
    address(&chip, 0)
    #expect(chip.readByte(3) == 11)
    #expect(chip.readByte(1) == 0) // Address reads restart the RGB sequence.
    #expect((0..<3).map { _ in chip.readByte(3) } == [11, 22, 33])
    chip.writeByte(0xF2, register: 1)
    #expect(chip.readByte(1) == 2) // Only twelve address bits exist.
}

@Test func bt463CursorAndWindowTransactions() {
    var chip = Bt463()
    func address(_ chip: inout Bt463, _ value: Int) {
        chip.writeByte(UInt8(truncatingIfNeeded: value), register: 0)
        chip.writeByte(UInt8(value >> 8), register: 1)
    }
    address(&chip, 0x100)
    for byte: UInt8 in [1, 2, 3, 4, 5, 6] { chip.writeByte(byte, register: 2) }
    #expect(chip.readByte(0) == 2 && chip.readByte(1) == 1)
    address(&chip, 0x100)
    #expect((0..<6).map { _ in chip.readByte(2) } == [1, 2, 3, 4, 5, 6])
    address(&chip, 0x30F)
    for byte: UInt8 in [0xAB, 0xCD, 0xEF] { chip.writeByte(byte, register: 2) }
    #expect(chip.readByte(0) == 0x10 && chip.readByte(1) == 3)
    address(&chip, 0x30F)
    chip.writeByte(0x12, register: 2)
    chip.writeByte(0x34, register: 2)
    address(&chip, 0x30F) // An interrupted write must not replace the entry.
    #expect((0..<3).map { _ in chip.readByte(2) } == [0xAB, 0xCD, 0xEF])
}
