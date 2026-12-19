import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// The NextBus interface chip of the NeXTcube, after NeXT's NextBus Interface Chip
// Specification: the Control register and the ID register on the board's bus at $02020000
// and $02020004, and the registers the chip shows the NextBus at $F0FFFFE8 and above.
private func nbicROM(_ program: [UInt8]) -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    // SSP $04010000, PC $100; bus-error vector (2) → $200.
    rom.replaceSubrange(0..<12, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0, 0, 0, 0x02, 0])
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    rom.replaceSubrange(0x200..<0x204, with: [0x4E, 0x72, 0x27, 0x00]) // STOP #$2700
    return rom
}

@Test(arguments: CPUModel.allCases) func nbicControlRegisterLanes(model: CPUModel) throws {
    var bus = try NeXTBus(rom: nbicROM([0x4E, 0x71]), model: model)
    #expect(try bus.longRead(at: 0x0202_0000) == 0x0800_0000) // Store Forward is on at power up
    // What the ROM and the kernel write: the ID with VALID, then the Control register.
    try bus.writeLong(0x8000_0000, at: 0x0202_0004)
    try bus.writeLong(0x0800_0000, at: 0x0202_0000)
    #expect(try bus.longRead(at: 0x0202_0000) == 0x0800_0000)
    // The register has three bits: two are kept, the third is the chip's to set.
    try bus.writeLong(0xFFFF_FFFF, at: 0x0202_0000)
    #expect(try bus.longRead(at: 0x0202_0000) == 0x1800_0000)
    try bus.writeByte(0x10, at: 0x0202_0000)
    #expect(try bus.readWord(at: 0x0202_0000) == 0x1000)
}

@Test(arguments: CPUModel.allCases) func nbicIDIsNotReadOnTheBoardsBus(model: CPUModel) throws {
    var bus = try NeXTBus(rom: nbicROM([0x4E, 0x71]), model: model)
    for address: UInt32 in [0x0202_0004, 0x0202_0007] {
        #expect(throws: NeXTBusError(address: address, write: false)) { try bus.readByte(at: address) }
    }
    // The chip is two words; what lies after them is not known, like the rest of the
    // device space.
    for address: UInt32 in [0x0202_0008, 0x0202_FFFF, 0x0203_0000] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
    }
}

// With no NeXTdimension, every slot but the CPU board's (slot 0) and the board spaces of
// slots 2 to 7 answer nothing. The CPU board's chip shows its Interrupt and Interrupt Mask
// registers and the ID, a byte to a word, at $F0FFFFE8 to $F0FFFFFF.
@Test(arguments: CPUModel.allCases) func nextBusSlotSpace(model: CPUModel) throws {
    var bus = try NeXTBus(rom: nbicROM([0x4E, 0x71]), model: model)
    try bus.writeLong(0x8765_4321, at: 0x0202_0004)
    #expect(try bus.longRead(at: 0xF0FF_FFF0) == 0x8700_0000)
    #expect(try bus.longRead(at: 0xF0FF_FFF4) == 0x6500_0000)
    #expect(try bus.longRead(at: 0xF0FF_FFF8) == 0x4300_0000)
    #expect(try bus.longRead(at: 0xF0FF_FFFC) == 0x2100_0000)
    #expect(try bus.readByte(at: 0xF0FF_FFE8) == 0)
    try bus.writeByte(0x80, at: 0xF0FF_FFEC)
    #expect(try bus.longRead(at: 0xF0FF_FFEC) == 0x8000_0000)
    // Over the NextBus only the mask's bit can be written.
    for address: UInt32 in [0xF0FF_FFED, 0xF0FF_FFE8, 0xF0FF_FFF0] { try bus.writeByte(0x55, at: address) }
    #expect(try bus.readByte(at: 0xF0FF_FFED) == 0 && bus.readByte(at: 0xF0FF_FFE8) == 0)
    #expect(try bus.longRead(at: 0xF0FF_FFF0) == 0x8700_0000)
    for address: UInt32 in [0xF0FF_FFE7, 0xF000_0000, 0xF2FF_FFF0, 0xFFFF_FFFC, 0x2000_0000, 0x7FFF_FFFF] {
        #expect(throws: NeXTBusError(address: address, write: false)) { try bus.readByte(at: address) }
        #expect(throws: NeXTBusError(address: address, write: true)) { try bus.writeByte(0, at: address) }
    }
}

@Test(arguments: CPUModel.allCases) func nbicBusErrorReachesGuestVector(model: CPUModel) throws {
    // MOVE.L $02020004,D0 (the ID register, which cannot be read here) → bus error →
    // handler at $200 stops the CPU.
    let machine = try NeXTMachine(rom: nbicROM([0x20, 0x39, 0x02, 0x02, 0x00, 0x04]), model: model)
    try machine.reset()
    try machine.run(instructions: 3)
    #expect(machine.cpu.programCounter == 0x204)
    #expect(machine.cpu.isStopped)
}
