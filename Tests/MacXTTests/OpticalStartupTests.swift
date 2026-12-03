import Foundation
import Testing
@testable import MacXT

private func opticalROM(_ program: [UInt8] = [0x4E, 0x70]) -> Data {
    var rom = [UInt8](repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<(0x100 + program.count), with: program)
    return Data(rom)
}

@Test func opticalAddressLanesAndSectorMask() throws {
    var bus = try NeXTBus(rom: opticalROM())
    try bus.writeLong(0x1234_AB00, at: 0x0201_2000)
    #expect(try bus.readLong(at: 0x0201_2000) == 0x1234_0B00)
    try bus.writeWord(0x5678, at: 0x0201_2000)
    #expect(try bus.readWord(at: 0x0201_2000) == 0x5678)
    for value in UInt16(0)...255 {
        try bus.writeByte(UInt8(value), at: 0x0201_2002)
        try bus.writeByte(UInt8(value), at: 0x0201_2003)
        try bus.writeByte(UInt8(value), at: 0x0201_2005)
        #expect(try bus.readByte(at: 0x0201_2002) == UInt8(value & 15))
        #expect(try bus.readByte(at: 0x0201_2003) == UInt8(value))
        #expect(try bus.readByte(at: 0x0201_2005) == UInt8(value))
        #expect(try bus.readByte(at: 0x0201_2004) == 0)
        #expect(bus.interruptLevel == 0)
    }
}

@Test func opticalResetStatusAndInterruptRelease() throws {
    var bus = try NeXTBus(rom: opticalROM())
    try bus.writeLong(0x1234_ABCD, at: 0x0201_2000)
    try bus.writeByte(0xFF, at: 0x0201_2005)
    try bus.writeLong(0x2000, at: 0x0200_7800)
    for value in UInt16(0)...255 where value & 2 == 0 {
        // Inject a stale disk bit through the existing writable board status register.
        try bus.writeLong(0x2001, at: 0x0200_7000)
        #expect(bus.interruptLevel == 3)
        try bus.writeByte(UInt8(value), at: 0x0201_2004)
        #expect(try bus.readLong(at: 0x0200_7000) == 1)
        #expect(bus.interruptLevel == 0)
        #expect(try bus.readWord(at: 0x0201_2004) == 0x00FF)
        #expect(try bus.readLong(at: 0x0201_2000) == 0x1234_0BCD)
    }
    try bus.writeLong(0x2001, at: 0x0200_7000)
    try bus.writeByte(0xFF, at: 0x0201_2005)
    #expect(try bus.readLong(at: 0x0200_7000) == 1)
    #expect(bus.interruptLevel == 0)
}

@Test func opticalUnsupportedControlsAndBounds() throws {
    var bus = try NeXTBus(rom: opticalROM())
    try bus.writeLong(0x2001, at: 0x0200_7000)
    for value in UInt16(0)...255 where value & 2 != 0 {
        #expect(throws: BoardRegisters.UnsupportedControl.opticalFloppySelect) {
            try bus.writeByte(UInt8(value), at: 0x0201_2004)
        }
        #expect(try bus.readLong(at: 0x0200_7000) == 0x2001)
    }
    for address: UInt32 in [0x0201_1FFF, 0x0201_2006, 0x0201_2007, 0x0201_2008, 0x0201_2016] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
        #expect(throws: MachineError.self) { try bus.writeByte(0, at: address) }
    }
}

@Test(arguments: CPUModel.allCases) func opticalGuestStartup(model: CPUModel) throws {
    // MOVE.L #$1234ABCD,address; MOVE.B #1,status; CLR.B status;
    // MOVE.B #$FF,mask; MOVE.L address,D0; STOP #$2700.
    let program: [UInt8] = [0x23, 0xFC, 0x12, 0x34, 0xAB, 0xCD, 2, 1, 0x20, 0,
                           0x13, 0xFC, 0, 1, 2, 1, 0x20, 4,
                           0x42, 0x39, 2, 1, 0x20, 4,
                           0x13, 0xFC, 0, 0xFF, 2, 1, 0x20, 5,
                           0x20, 0x39, 2, 1, 0x20, 0,
                           0x23, 0xC0, 4, 0, 0, 0,
                           0x4E, 0x72, 0x27, 0]
    let machine = try NeXTMachine(rom: opticalROM(program), model: model)
    try machine.run(instructions: 10)
    #expect(machine.instructions == 7)
    #expect(machine.cpu.isStopped)
    #expect(try machine.bus.readLong(at: NeXTBus.ramBase) == 0x1234_0BCD)
    #expect(try machine.bus.readWord(at: 0x0201_2004) == 0x00FF)
    #expect(machine.bus.interruptLevel == 0)
}

@Test(arguments: CPUModel.allCases) func opticalHostAndGuestReset(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: opticalROM(), model: model)
    for hostReset in [false, true] {
        try machine.bus.writeLong(0x1234_ABCD, at: 0x0201_2000)
        try machine.bus.writeByte(0xFF, at: 0x0201_2005)
        try machine.bus.writeByte(0x55, at: NeXTBus.ramBase)
        try machine.bus.writeByte(0xAA, at: NeXTBus.videoBase)
        if hostReset { try machine.reset() } else { try machine.run(instructions: 1) }
        #expect(try machine.bus.readLong(at: 0x0201_2000) == 0)
        #expect(try machine.bus.readWord(at: 0x0201_2004) == 0)
        #expect(try machine.bus.readByte(at: NeXTBus.ramBase) == 0x55)
        #expect(try machine.bus.readByte(at: NeXTBus.videoBase) == 0xAA)
    }
}
