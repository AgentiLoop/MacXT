import Foundation
import Testing
@testable import MacXT

private func boardTestROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    // SSP $04010000, PC $100; RESET; NOP; STOP #$2700.
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x108, with: [0x4E, 0x70, 0x4E, 0x71, 0x4E, 0x72, 0x27, 0])
    return rom
}

@Test(arguments: CPUModel.allCases) func boardIdentificationIsImmutable(model: CPUModel) throws {
    var bus = try NeXTBus(rom: boardTestROM(), model: model)
    let identity: UInt32 = model == .m68040 ? 0x0001_2052 : 0x0001_0152
    #expect(try bus.readLong(at: 0x0200_C000) == identity)
    #expect(try bus.readWord(at: 0x0200_C000) == 1)
    for lane in UInt32(0)..<4 {
        #expect(try bus.readByte(at: 0x0200_C000 + lane)
            == UInt8(truncatingIfNeeded: identity >> ((3 - lane) * 8)))
        #expect(try bus.readByte(at: 0x0200_C800 + lane) == 0)
    }
    try bus.writeLong(0xFFFF_FFFF, at: 0x0200_C000)
    try bus.writeLong(0xFFFF_FFFF, at: 0x0200_C800)
    #expect(try bus.readLong(at: 0x0200_C000) == identity)
    #expect(try bus.readLong(at: 0x0200_C800) == 0)
}

@Test func bmapByteWordAndLongLanes() throws {
    var bus = try NeXTBus(rom: boardTestROM())
    for register in UInt32(0)..<16 {
        let address = 0x020C_0000 + register * 4
        let status: UInt32 = register == 13 ? 0x2000_0000 : 0
        #expect(try bus.readLong(at: address) == status)
        try bus.writeLong(0x1234_5678, at: address)
        #expect(try bus.readLong(at: address) == 0x1234_5678 | status)
        #expect(try bus.readWord(at: address + 2) == 0x5678)
        try bus.writeByte(0xAB, at: address + 1)
        #expect(try bus.readLong(at: address) == 0x12AB_5678 | status)
        try bus.writeWord(0xCDEF, at: address + 2)
        #expect(try bus.readLong(at: address) == 0x12AB_CDEF | status)
        try bus.writeWord(0xFEDC, at: address)
        #expect(try bus.readLong(at: address) == 0xFEDC_CDEF | status)
    }
    // Ethernet is disconnected: heartbeat input cannot be cleared by a register write.
    try bus.writeLong(0, at: 0x020C_0034)
    #expect(try bus.readLong(at: 0x020C_0034) == 0x2000_0000)
    #expect(try bus.readByte(at: 0x020C_0034) == 0x20)
    try bus.writeByte(0x80, at: 0x020C_0034)
    #expect(try bus.readLong(at: 0x020C_0034) == 0xA000_0000)
}

@Test func boardMappingRemainsBounded() throws {
    var bus = try NeXTBus(rom: boardTestROM())
    for address: UInt32 in [0x0200_BFFF, 0x0200_C004, 0x0200_C7FF, 0x0200_C804,
                           0x0200_D000, 0x020B_FFFF, 0x020C_0040, 0x820B_FFFF,
                           0x820C_0040, 0x8200_C000] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
        #expect(throws: MachineError.self) { try bus.writeByte(0, at: address) }
    }
    var cube030 = try NeXTBus(rom: boardTestROM(), model: .m68030)
    #expect(throws: MachineError.self) { try cube030.readLong(at: 0x020C_0008) }
    #expect(throws: MachineError.self) { try cube030.writeLong(0, at: 0x020C_0008) }
}

@Test func boardResetRetainsRAMAndVRAM() throws {
    let machine = try NeXTMachine(rom: boardTestROM(), model: .m68040)
    try machine.bus.writeLong(0x1234_5678, at: 0x020C_0008)
    try machine.bus.writeLong(0x8765_4321, at: NeXTBus.ramBase)
    try machine.bus.writeByte(0x1B, at: NeXTBus.videoBase)
    try machine.reset()
    #expect(try machine.bus.readLong(at: 0x020C_0008) == 0)
    #expect(try machine.bus.readLong(at: 0x020C_0034) == 0x2000_0000)
    #expect(try machine.bus.readLong(at: NeXTBus.ramBase) == 0x8765_4321)
    #expect(machine.bus.video[0] == 0x1B)
    try machine.bus.writeLong(0xFFFF_FFFF, at: 0x020C_0020)
    try machine.run(instructions: 1) // Guest RESET must drive the device reset hook too.
    #expect(machine.instructions == 1)
    #expect(machine.cpu.programCounter == 0x102)
    #expect(try machine.bus.readLong(at: 0x020C_0020) == 0)
    #expect(try machine.bus.readLong(at: 0x0200_C000) == 0x0001_2052)
    #expect(try machine.bus.readLong(at: NeXTBus.ramBase) == 0x8765_4321)
    #expect(machine.bus.video[0] == 0x1B)
}

@Test func cpuExecutesStartupBoardAccesses() throws {
    var rom = boardTestROM()
    // MOVE.L #$12345678,$020C0008; MOVE.L $0200C800,D0; STOP #$2700.
    rom.replaceSubrange(0x100..<0x114, with: [
        0x23, 0xFC, 0x12, 0x34, 0x56, 0x78, 0x02, 0x0C, 0, 8,
        0x20, 0x39, 0x02, 0, 0xC8, 0, 0x4E, 0x72, 0x27, 0
    ])
    let machine = try NeXTMachine(rom: rom, model: .m68040)
    try machine.run(instructions: 10)
    #expect(machine.instructions == 3)
    #expect(machine.cpu.isStopped)
    #expect(try machine.bus.readLong(at: 0x020C_0008) == 0x1234_5678)
    if case .m68040(let cpu) = machine.cpu {
        #expect(cpu[data: 0] == 0)
    } else {
        Issue.record("Unexpected CPU adapter")
    }
}
