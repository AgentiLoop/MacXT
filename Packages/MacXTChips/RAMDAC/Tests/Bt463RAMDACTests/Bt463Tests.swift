import Testing
import Bt463RAMDAC

// The register map is NetBSD's bt463reg.h (from Brooktree's data sheet, which is not held): the address register
// pair, the indirect registers with their cycles, 528 palette entries of three bytes.
private func select(_ chip: inout Bt463, _ address: Int) {
    chip.writeByte(UInt8(truncatingIfNeeded: address), register: 0)
    chip.writeByte(UInt8(truncatingIfNeeded: address >> 8), register: 1)
}

@Test func bt463AddressCyclesAndPaletteBoundary() {
    var chip = Bt463()
    select(&chip, 0x20F)
    for byte: UInt8 in [1, 2, 3, 4, 5, 6] { chip.writeByte(byte, register: 3) }
    #expect(chip.readByte(0) == 0x11 && chip.readByte(1) == 2) // the address moves on after each entry
    select(&chip, 0x20F)
    #expect((0..<3).map { _ in chip.readByte(3) } == [1, 2, 3])
    #expect((0..<3).map { _ in chip.readByte(3) } == [0, 0, 0]) // entry 0x210 does not exist
    select(&chip, 0xFFF)
    for _ in 0..<3 { chip.writeByte(0xFF, register: 3) }
    #expect(chip.readByte(0) == 0 && chip.readByte(1) == 0)     // twelve address bits
    select(&chip, 0)
    for byte: UInt8 in [11, 22, 33] { chip.writeByte(byte, register: 3) }
    select(&chip, 0)
    #expect((0..<3).map { _ in chip.readByte(3) } == [11, 22, 33])
}

@Test func bt463RegistersTakeTheirNumberOfCycles() {
    var chip = Bt463()
    // Three cycles: the cursor colours, the output signature and the window type table.
    for address in [0x100, 0x101, 0x20F, 0x300, 0x30F] {
        select(&chip, address)
        for byte: UInt8 in [0xAB, 0xCD, 0xEF] { chip.writeByte(byte, register: 2) }
        #expect(chip.readByte(0) == UInt8(truncatingIfNeeded: address + 1))
        select(&chip, address)
        #expect((0..<3).map { _ in chip.readByte(2) } == [0xAB, 0xCD, 0xEF])
    }
    // One cycle: the command, read mask, blink mask and test registers.
    for address in [0x201, 0x203, 0x205, 0x20C, 0x20D] {
        select(&chip, address)
        chip.writeByte(UInt8(address & 0xFF), register: 2)
        #expect(chip.readByte(0) == UInt8(truncatingIfNeeded: address + 1))
        select(&chip, address)
        #expect(chip.readByte(2) == UInt8(address & 0xFF))
    }
    // Where there is no register nothing is kept and the address stays.
    select(&chip, 0x204)
    chip.writeByte(0x55, register: 2)
    #expect(chip.readByte(0) == 0x04 && chip.readByte(2) == 0)
}

@Test func bt463IDAndRevisionAreReadOnly() {
    var chip = Bt463()
    for address in [0x200, 0x220] {
        select(&chip, address)
        chip.writeByte(0xFF, register: 2)
        select(&chip, address)
        #expect(chip.readByte(2) == 0)
        #expect(chip.readByte(0) == UInt8(truncatingIfNeeded: address + 1))
    }
}

@Test func bt463LoadingTheAddressRestartsTheThreeCycles() {
    var chip = Bt463()
    select(&chip, 0x100)
    chip.writeByte(1, register: 2)
    chip.writeByte(2, register: 2)
    select(&chip, 0x100)
    for byte: UInt8 in [7, 8, 9] { chip.writeByte(byte, register: 2) }
    select(&chip, 0x100)
    #expect((0..<3).map { _ in chip.readByte(2) } == [7, 8, 9])
}

/// Every register keeps its own bytes: none lies on another's, or on the palette's.
@Test func bt463KeepsEveryRegisterApart() {
    let banks: [(first: Int, count: Int, cycles: Int)] = [(0x100, 2, 3), (0x201, 3, 1), (0x205, 9, 1), (0x20E, 2, 3), (0x300, 16, 3)]
    var chip = Bt463(), next: UInt8 = 0
    func byte() -> UInt8 { next = next &* 5 &+ 1; return next }
    select(&chip, 0)
    for _ in 0..<(528 * 3) { chip.writeByte(byte(), register: 3) }
    for bank in banks {
        select(&chip, bank.first)
        for _ in 0..<(bank.count * bank.cycles) { chip.writeByte(byte(), register: 2) }
    }
    next = 0
    select(&chip, 0)
    for _ in 0..<(528 * 3) { #expect(chip.readByte(3) == byte()) }
    for bank in banks {
        select(&chip, bank.first)
        for _ in 0..<(bank.count * bank.cycles) { #expect(chip.readByte(2) == byte()) }
    }
}

/// A register of one byte reached in the middle of a colour takes one byte like any other time, and
/// the next register follows: the place in the colour does not carry on past it.
@Test func bt463OneByteRegistersEndAColourLeftUnfinished() {
    for left in 1...2 {
        var chip = Bt463()
        select(&chip, 0x201)
        for _ in 0..<left { chip.writeByte(9, register: 3) }
        for value: UInt8 in [0x11, 0x22, 0x33] { chip.writeByte(value, register: 2) }
        #expect(chip.readByte(0) == 0x04)
        for _ in 0..<3000 { chip.writeByte(0x55, register: 2) }     // no register at $204: it stays
        select(&chip, 0x201)
        #expect((0..<3).map { _ in chip.readByte(2) } == [0x11, 0x22, 0x33])
    }
}
