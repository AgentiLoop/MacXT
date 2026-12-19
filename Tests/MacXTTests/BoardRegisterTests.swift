import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func boardTestROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    // SSP $04010000, PC $100; RESET; NOP; STOP #$2700.
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x108, with: [0x4E, 0x70, 0x4E, 0x71, 0x4E, 0x72, 0x27, 0])
    return rom
}

@Test(arguments: CPUModel.allCases) func boardIdentificationIsImmutable(model: CPUModel) throws {
    var bus = try NeXTBus(rom: boardTestROM(), model: model)
    // The ROM's fields: CPUrev $20 (the 68040 cube), ccms 2 (25 MHz).
    let identity: UInt32 = 0x0000_2002
    #expect(try bus.longRead(at: 0x0200_C000) == identity)
    #expect(try bus.readWord(at: 0x0200_C002) == 0x2002)
    for lane in UInt32(0)..<4 {
        #expect(try bus.readByte(at: 0x0200_C000 + lane)
            == UInt8(truncatingIfNeeded: identity >> ((3 - lane) * 8)))
        #expect(try bus.readByte(at: 0x0200_C800 + lane) == 0)
    }
    try bus.writeLong(0xFFFF_FFFF, at: 0x0200_C000)
    try bus.writeLong(0xFFFF_FFFF, at: 0x0200_C800)
    #expect(try bus.longRead(at: 0x0200_C000) == identity)
    #expect(try bus.longRead(at: 0x0200_C800) == 0)
}

@Test func bmapByteWordAndLongLanes() throws {
    var bus = try NeXTBus(rom: boardTestROM())
    for register in UInt32(0)..<16 {
        let address = 0x020C_0000 + register * 4
        let status: UInt32 = register == 13 ? 0x2000_0000 : 0
        // Byte $34 reads bit $20 set while nothing is attached to the network connector.
        let visible = { (value: UInt32) in value | status }
        #expect(try bus.longRead(at: address) == status)
        try bus.writeLong(0x1234_5678, at: address)
        #expect(try bus.longRead(at: address) == visible(0x1234_5678))
        #expect(try bus.readWord(at: address + 2) == 0x5678)
        try bus.writeByte(0xAB, at: address + 1)
        #expect(try bus.longRead(at: address) == visible(0x12AB_5678))
        try bus.writeWord(0xCDEF, at: address + 2)
        #expect(try bus.longRead(at: address) == visible(0x12AB_CDEF))
        try bus.writeWord(0xFEDC, at: address)
        #expect(try bus.longRead(at: address) == visible(0xFEDC_CDEF))
    }
    // Nothing attached: the bit cannot be cleared by a register write.
    try bus.writeLong(0, at: 0x020C_0034)
    #expect(try bus.longRead(at: 0x020C_0034) == 0x2000_0000)
    #expect(try bus.readByte(at: 0x020C_0034) == 0x20)
    try bus.writeByte(0x80, at: 0x020C_0034)
    #expect(try bus.longRead(at: 0x020C_0034) == 0xA000_0000)
}

@Test func boardMappingRemainsBounded() throws {
    var bus = try NeXTBus(rom: boardTestROM())
    for address: UInt32 in [0x0200_BFFF, 0x0200_C004, 0x0200_C7FF, 0x0200_C804,
                           0x0200_D004, 0x0200_6FFF, 0x0200_7004, 0x0200_77FF,
                           0x0200_7804, 0x0200_CFFF, 0x020B_FFFF, 0x020C_0040, 0x820B_FFFF,
                           0x820C_0040, 0x8200_C000] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
        #expect(throws: MachineError.self) { try bus.writeByte(0, at: address) }
    }

}

@Test func scr2SoftwareInterruptsAndRegisterLanes() throws {
    var bus = try NeXTBus(rom: boardTestROM())
    #expect(try bus.longRead(at: 0x0200_D000) == 0)
    try bus.writeByte(3, at: 0x0200_D000)
    #expect(try bus.longRead(at: 0x0200_7000) == 3)
    #expect(bus.interruptLevel == 0) // Pending, but masked.
    try bus.writeLong(1, at: 0x0200_7800)
    #expect(bus.interruptLevel == 1)
    try bus.writeByte(3, at: 0x0200_7803)
    #expect(bus.interruptLevel == 2)
    try bus.writeByte(1, at: 0x0200_D000)
    #expect(bus.interruptLevel == 1)
    try bus.writeByte(0, at: 0x0200_D000)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    #expect(bus.interruptLevel == 0)
    // The mask is a register; the status is the devices' and takes no write.
    try bus.writeLong(0x1234_5678, at: 0x0200_7800)
    #expect(try bus.readWord(at: 0x0200_7800) == 0x1234)
    #expect(try bus.readByte(at: 0x0200_7803) == 0x78)
    try bus.writeWord(0xABCD, at: 0x0200_7802)
    #expect(try bus.longRead(at: 0x0200_7800) == 0x1234_ABCD)
    try bus.writeLong(0x1234_5678, at: 0x0200_7000)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    bus.pendingInterruptBits = 0x1234_ABCD
    #expect(try bus.readWord(at: 0x0200_7000) == 0x1234 && bus.readByte(at: 0x0200_7003) == 0xCD)
    try bus.writeLong(0x0012_8601, at: 0x0200_D000) // Idle configuration; no RTC CE.
    #expect(try bus.longRead(at: 0x0200_D000) == 0x0012_8601)
    bus.resetDevices()
    for address: UInt32 in [0x0200_D000, 0x0200_7000, 0x0200_7800] {
        #expect(try bus.longRead(at: address) == 0)
    }
    #expect(bus.interruptLevel == 0)
}

@Test func interruptPriorityAndTimerRouting() throws {
    var bus = try NeXTBus(rom: boardTestROM())
    try bus.writeLong(.max, at: 0x0200_7800)
    // NeXT's intr.h: two bits of level 7 from the top, twelve of 6, three of 5, one of 4,
    // twelve of 3, one of 2, one of 1.
    for bit in 0..<32 {
        bus.pendingInterruptBits = UInt32(1) << bit
        let level = bit < 2 ? bit + 1 : bit < 14 ? 3 : bit == 14 ? 4 : bit < 18 ? 5 : bit < 30 ? 6 : 7
        #expect(bus.interruptLevel == level)
    }
    bus.pendingInterruptBits = 0
    #expect(bus.interruptLevel == 0)
    // The ROM's "timeripl7": the system timer at level 7.
    bus.pendingInterruptBits = 0x2000_0003
    #expect(bus.interruptLevel == 6)
    try bus.writeByte(0x80, at: 0x0200_D002)
    #expect(bus.interruptLevel == 7)
    try bus.writeLong(3, at: 0x0200_7800)
    #expect(bus.interruptLevel == 2)
}

@Test func scr2UnsupportedDeviceActivationDoesNotLatch() throws {
    var bus = try NeXTBus(rom: boardTestROM())
    for (lane, value): (UInt32, UInt8) in [(0, 0x87), (0, 7), (0, 4)] {
        #expect(throws: BoardRegisters.UnsupportedControl.self) {
            try bus.writeByte(value, at: 0x0200_D000 + lane)
        }
        #expect(try bus.longRead(at: 0x0200_D000) == 0)
        #expect(try bus.longRead(at: 0x0200_7000) == 0)
    }
}

// Non-Turbo SCR2_ROM latches without remapping ROM.
@Test func scr2ROMBitLatchesWithoutRemapping() throws {
    let rom = boardTestROM()
    var bus = try NeXTBus(rom: rom)
    for value: UInt8 in [0x80, 0x81, 0x01, 0x00, 0x80] {
        try bus.writeByte(value, at: 0x0200_D003)
        #expect(try bus.readByte(at: 0x0200_D003) == value)
        #expect(try bus.longRead(at: 0x0200_D000) == UInt32(value))
        for offset: UInt32 in [0, 4, 0x1FFFC] {
            let expected = rom.count > Int(offset) + 3
                ? rom[Int(offset)..<Int(offset) + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } : 0
            #expect(try bus.longRead(at: offset) == expected)
            #expect(try bus.longRead(at: 0x0100_0000 + offset) == expected)
        }
        #expect(throws: MachineError.self) { try bus.writeByte(0, at: 0) }
        #expect(try bus.longRead(at: 0x0200_7000) == 0)
    }
    bus.resetDevices()
    #expect(try bus.readByte(at: 0x0200_D003) == 0)
}

private func interruptTestROM(mask: UInt8, clearSoftwareInterrupt: Bool) -> Data {
    var rom = boardTestROM()
    for level in 1...7 {
        let vector = (24 + level) * 4
        rom.replaceSubrange(vector..<vector + 4, with: [0, 0, 2, 0])
    }
    rom.replaceSubrange(0x100..<0x108, with: [0x4E, 0x72, mask, 0, 0x4E, 0x72, 0x27, 0])
    if clearSoftwareInterrupt {
        // MOVE.B #0,$0200D000; RTE.
        rom.replaceSubrange(0x200..<0x20A, with: [0x13, 0xFC, 0, 0, 2, 0, 0xD0, 0, 0x4E, 0x73])
    } else {
        rom.replaceSubrange(0x200..<0x204, with: [0x4E, 0x71, 0x4E, 0x73])
    }
    return rom
}

@Test(arguments: CPUModel.allCases) func softwareInterruptWakesStopAndReturns(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: interruptTestROM(mask: 0x21, clearSoftwareInterrupt: true), model: model)
    try machine.run(instructions: 1)
    #expect(machine.cpu.isStopped && machine.cpu.programCounter == 0x104)
    try machine.bus.writeByte(3, at: 0x0200_D000)
    try machine.bus.writeLong(1, at: 0x0200_7800)
    try machine.run(instructions: 1) // SR masks level 1, even though board enables it.
    #expect(machine.cpu.isStopped && machine.instructions == 1)
    try machine.bus.writeLong(3, at: 0x0200_7800)
    try machine.run(instructions: 1)
    #expect(!machine.cpu.isStopped && machine.cpu.programCounter == 0x208)
    #expect(machine.bus.interruptLevel == 0)
    let frame: UInt32 = 0x0401_0000 - 8
    #expect(try machine.bus.readWord(at: frame) == 0x2100)
    #expect(try machine.bus.longRead(at: frame + 2) == 0x104)
    try machine.run(instructions: 1) // RTE restores the stopped instruction's successor.
    #expect(machine.cpu.programCounter == 0x104 && machine.instructions == 3)
    try machine.run(instructions: 1)
    #expect(machine.cpu.isStopped && machine.cpu.programCounter == 0x108)
    try machine.reset()
    #expect(machine.bus.interruptLevel == 0 && machine.instructions == 0)
}

@Test(arguments: CPUModel.allCases) func levelSevenRequiresNewTransition(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: interruptTestROM(mask: 0x27, clearSoftwareInterrupt: false), model: model)
    try machine.run(instructions: 1)
    machine.bus.pendingInterruptBits = 0x8000_0000
    try machine.bus.writeLong(0x8000_0000, at: 0x0200_7800)
    try machine.run(instructions: 1)
    #expect(machine.cpu.programCounter == 0x202)
    try machine.run(instructions: 1)
    #expect(machine.cpu.programCounter == 0x104) // No repeated NMI while line remains high.
    machine.bus.pendingInterruptBits = 0
    try machine.run(instructions: 1)
    #expect(machine.cpu.isStopped)
    machine.bus.pendingInterruptBits = 0x8000_0000
    try machine.run(instructions: 1)
    #expect(machine.cpu.programCounter == 0x202 && !machine.cpu.isStopped)
}

@Test func boardResetRetainsRAMAndVRAM() throws {
    let machine = try NeXTMachine(rom: boardTestROM(), model: .m68040)
    try machine.bus.writeLong(0x1234_5678, at: 0x020C_0008)
    try machine.bus.writeLong(0x8765_4321, at: NeXTBus.ramBase)
    try machine.bus.writeByte(0x1B, at: NeXTBus.videoBase)
    try machine.reset()
    #expect(try machine.bus.longRead(at: 0x020C_0008) == 0)
    #expect(try machine.bus.longRead(at: 0x020C_0034) == 0x2000_0000)
    #expect(try machine.bus.longRead(at: NeXTBus.ramBase) == 0x8765_4321)
    #expect(machine.bus.video[0] == 0x1B)
    try machine.bus.writeLong(0xFFFF_FFFF, at: 0x020C_0020)
    try machine.run(instructions: 1) // Guest RESET must drive the device reset hook too.
    #expect(machine.instructions == 1)
    #expect(machine.cpu.programCounter == 0x102)
    #expect(try machine.bus.longRead(at: 0x020C_0020) == 0)
    #expect(try machine.bus.longRead(at: 0x0200_C000) == 0x0000_2002)
    #expect(try machine.bus.longRead(at: NeXTBus.ramBase) == 0x8765_4321)
    #expect(machine.bus.video[0] == 0x1B)
}

@Test(arguments: CPUModel.allCases) func memoryTimingLanesAndBounds(model: CPUModel) throws {
    var bus = try NeXTBus(rom: boardTestROM(), model: model)
    for lane in UInt32(0)..<5 {
        #expect(try bus.readByte(at: 0x0200_6010 + lane) == 0)
        try bus.writeByte(UInt8(lane + 1), at: 0x0200_6010 + lane)
    }
    #expect(try bus.longRead(at: 0x0200_6010) == 0x0102_0304)
    #expect(try bus.readByte(at: 0x0200_6014) == 5)
    try bus.writeLong(0x89AB_CDEF, at: 0x0200_6010)
    #expect(try bus.readWord(at: 0x0200_6010) == 0x89AB)
    #expect(try bus.readWord(at: 0x0200_6012) == 0xCDEF)
    try bus.writeWord(0x1234, at: 0x0200_6012)
    #expect(try bus.longRead(at: 0x0200_6010) == 0x89AB_1234)
    #expect(try bus.readByte(at: 0x0200_6014) == 5)
    for address: UInt32 in [0x0200_6015, 0x0200_601F, 0x8200_6010] { // $0200600F is Ethernet
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
        #expect(throws: MachineError.self) { try bus.writeByte(0, at: address) }
    }
    #expect(throws: MachineError.self) { try bus.readWord(at: 0x0200_6014) }
    #expect(throws: MachineError.self) { try bus.longRead(at: 0x0200_6012) }
}

@Test(arguments: CPUModel.allCases) func memoryTimingHostAndGuestReset(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: boardTestROM(), model: model)
    for guestReset in [false, true] {
        try machine.bus.writeLong(.max, at: 0x0200_6010)
        try machine.bus.writeByte(.max, at: 0x0200_6014)
        try machine.bus.writeLong(0x1234_5678, at: NeXTBus.ramBase)
        try machine.bus.writeByte(0x1B, at: NeXTBus.videoBase)
        if guestReset {
            try machine.run(instructions: 1) // RESET from boardTestROM.
            #expect(machine.cpu.programCounter == 0x102)
        } else {
            try machine.reset()
        }
        for lane in UInt32(0)..<5 {
            #expect(try machine.bus.readByte(at: 0x0200_6010 + lane) == 0)
        }
        #expect(try machine.bus.longRead(at: NeXTBus.ramBase) == 0x1234_5678)
        #expect(machine.bus.video[0] == 0x1B)
    }
}

@Test(arguments: CPUModel.allCases) func cpuExecutesMemoryTimingAccesses(model: CPUModel) throws {
    var rom = boardTestROM()
    // MOVE.L #$12345678,$02006010; MOVE.B #$9A,$02006014;
    // MOVE.L $02006010,$04000000; MOVE.B $02006014,$04000004; STOP #$2700.
    let program: [UInt8] = [
        0x23, 0xFC, 0x12, 0x34, 0x56, 0x78, 0x02, 0, 0x60, 0x10,
        0x13, 0xFC, 0, 0x9A, 0x02, 0, 0x60, 0x14,
        0x23, 0xF9, 0x02, 0, 0x60, 0x10, 0x04, 0, 0, 0,
        0x13, 0xF9, 0x02, 0, 0x60, 0x14, 0x04, 0, 0, 4,
        0x4E, 0x72, 0x27, 0
    ]
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    let machine = try NeXTMachine(rom: rom, model: model)
    try machine.run(instructions: 10)
    #expect(machine.instructions == 5 && machine.cpu.isStopped)
    #expect(try machine.bus.longRead(at: NeXTBus.ramBase) == 0x1234_5678)
    #expect(try machine.bus.readByte(at: NeXTBus.ramBase + 4) == 0x9A)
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
    #expect(try machine.bus.longRead(at: 0x020C_0008) == 0x1234_5678)
    #expect(machine.cpu.m68040[data: 0] == 0)
}

// The system timer on the bus: the count bytes, "update" and "enable", the interrupt when
// the counter reaches 0, taken back by reading the control byte.
@Test func hardclockCountsMicrosecondsAndInterrupts() throws {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    var bus = try NeXTBus(rom: rom, model: .m68040)
    #expect(try bus.readByte(at: 0x0201_6000) == 0 && bus.readByte(at: 0x0201_6001) == 0)
    try bus.writeByte(0x00, at: 0x0211_6000) // the ROM's and the kernel's address for it
    try bus.writeByte(100, at: 0x0201_6001)
    try bus.writeByte(0xC0, at: 0x0201_6004)           // update and enable
    #expect(try bus.readByte(at: 0x0201_6004) == 0x80)
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 40) { try bus.tick() }
    let low = try bus.readByte(at: 0x0201_6001)
    #expect((59...61).contains(low))
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000_0000 == 0)
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 61) { try bus.tick() }
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000_0000 != 0)
    _ = try bus.readByte(at: 0x0201_6004)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000_0000 == 0)
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 101) { try bus.tick() } // round again
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000_0000 != 0)
    try bus.writeByte(0x00, at: 0x0201_6004)            // stopped; the interrupt stands until it is read
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000_0000 != 0)
    #expect(try bus.readByte(at: 0x0201_6004) == 0)
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 200) { try bus.tick() }
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000_0000 == 0)
    // Three registers, once.
    for address: UInt32 in [0x0201_6002, 0x0201_6009, 0x0201_600C] {
        #expect(throws: (any Error).self) { try bus.readByte(at: address) }
    }
}

// A 20-bit microsecond count latched by reading byte 0.
@Test func eventCounterCountsMicroseconds() throws {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    var bus = try NeXTBus(rom: rom, model: .m68040)
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 300) { try bus.tick() }
    let count = try bus.longRead(at: 0x0211_A000) // through the device-space mirror, as the ROM reads it
    #expect((299...301).contains(count))
    for _ in 0..<NeXTBus.instructions(forMicroseconds: 10) { try bus.tick() }
    #expect(try bus.readByte(at: 0x0201_A003) == UInt8(truncatingIfNeeded: count)) // still the latch
    try bus.writeByte(0x5A, at: 0x0201_A002) // no guest writes it; nothing changes
    #expect(try bus.readByte(at: 0x0201_A002) == UInt8(truncatingIfNeeded: count >> 8))
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0201_A004) }
}
