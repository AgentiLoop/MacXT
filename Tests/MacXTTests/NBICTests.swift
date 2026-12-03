import Foundation
import Testing
import M68K
@testable import MacXT

// Previous src/nbic.c (itomato mirror HEAD 3c34677) lines 29–36 and 146–244:
// non-Turbo cube NBIC at $02020000 (64 KiB). Bytes 0–3 are the read/write control
// register; bytes 4–7 write the ID register and bus-error on read; the rest of the
// bank bus-errors. Mapped for every non-Station machine (src/cpu/memory.c 1189–1193).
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
    #expect(try bus.readLong(at: 0x0202_0000) == 0)
    try bus.writeLong(0x1234_5678, at: 0x0202_0000)
    #expect(try bus.readLong(at: 0x0202_0000) == 0x1234_5678)
    try bus.writeByte(0xAB, at: 0x0202_0002)
    #expect(try bus.readWord(at: 0x0202_0002) == 0xAB78)
    // The ID register is write-only here; writing it is accepted.
    try bus.writeLong(0x8000_0001, at: 0x0202_0004)
    #expect(try bus.readLong(at: 0x0202_0000) == 0x1234_AB78)
}

@Test(arguments: CPUModel.allCases) func nbicReservedBytesRaiseBusErrors(model: CPUModel) throws {
    var bus = try NeXTBus(rom: nbicROM([0x4E, 0x71]), model: model)
    for address: UInt32 in [0x0202_0004, 0x0202_0007, 0x0202_0008, 0x0202_FFFF] {
        #expect(throws: NeXTBusError(address: address, write: false)) { try bus.readByte(at: address) }
    }
    for address: UInt32 in [0x0202_0008, 0x0202_FFFF] {
        #expect(throws: NeXTBusError(address: address, write: true)) { try bus.writeByte(0, at: address) }
    }
    // Outside the 64 KiB bank the host still reports an unimplemented access.
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0203_0000) }
}

// Previous src/NextBus.cpp 14–73 and 178–186: with no NeXTdimension, every slot but the
// CPU board (slot 0) and board spaces 2–7 bus-error. src/nbic.c 255–280: the CPU slot
// exposes interrupt status/mask and the ID bytes at $F0FFFFE8–$F0FFFFFF.
@Test(arguments: CPUModel.allCases) func nextBusSlotSpace(model: CPUModel) throws {
    var bus = try NeXTBus(rom: nbicROM([0x4E, 0x71]), model: model)
    try bus.writeLong(0x8765_4321, at: 0x0202_0004)
    #expect(try bus.readLong(at: 0xF0FF_FFF0) == 0x8700_0000)
    #expect(try bus.readLong(at: 0xF0FF_FFF4) == 0x6500_0000)
    #expect(try bus.readLong(at: 0xF0FF_FFF8) == 0x4300_0000)
    #expect(try bus.readLong(at: 0xF0FF_FFFC) == 0x2100_0000)
    #expect(try bus.readByte(at: 0xF0FF_FFE8) == 0)
    try bus.writeByte(0x80, at: 0xF0FF_FFEC)
    #expect(try bus.readLong(at: 0xF0FF_FFEC) == 0x8000_0000)
    try bus.writeByte(0x55, at: 0xF0FF_FFED) // ignored
    #expect(try bus.readByte(at: 0xF0FF_FFED) == 0)
    for address: UInt32 in [0xF0FF_FFE7, 0xF000_0000] {
        #expect(throws: NeXTBusError(address: address, write: false)) { try bus.readByte(at: address) }
    }
    for address: UInt32 in [0xF0FF_FFE8, 0xF0FF_FFF0, 0xF0FF_FFE7] {
        #expect(throws: NeXTBusError(address: address, write: true)) { try bus.writeByte(0, at: address) }
    }
    for address: UInt32 in [0xF2FF_FFF0, 0xFFFF_FFFC, 0x2000_0000, 0x7FFF_FFFF] {
        #expect(throws: NeXTBusError(address: address, write: false)) { try bus.readByte(at: address) }
        #expect(throws: NeXTBusError(address: address, write: true)) { try bus.writeByte(0, at: address) }
    }
}

@Test(arguments: [CPUModel.m68030, .m68040]) func nbicBusErrorReachesGuestVector(model: CPUModel) throws {
    // MOVE.L $02020008,D0 → bus error → handler at $200 stops the CPU.
    let machine = try NeXTMachine(rom: nbicROM([0x20, 0x39, 0x02, 0x02, 0x00, 0x08]), model: model)
    try machine.reset()
    try machine.run(instructions: 3)
    #expect(machine.cpu.programCounter == 0x204)
    #expect(machine.cpu.isStopped)
}
