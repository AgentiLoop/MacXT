import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func brightnessROM(_ program: [UInt8] = [0x4E, 0x70]) -> Data {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    return rom
}

@Test(arguments: CPUModel.allCases) func brightnessLanesAndBounds(model: CPUModel) throws {
    var bus = try NeXTBus(rom: brightnessROM(), model: model)
    #expect(try bus.longRead(at: 0x0201_0000) == 0)
    try bus.writeLong(0x1234_5678, at: 0x0201_0000)
    for lane in UInt32(0)..<4 {
        #expect(try bus.readByte(at: 0x0201_0000 + lane)
            == UInt8(truncatingIfNeeded: 0x1234_5678 as UInt32 >> ((3 - lane) * 8)))
    }
    try bus.writeByte(0xAB, at: 0x0201_0001)
    try bus.writeWord(0xCDEF, at: 0x0201_0002)
    #expect(try bus.readWord(at: 0x0201_0000) == 0x12AB)
    #expect(try bus.longRead(at: 0x0201_0000) == 0x12AB_CDEF)
    for address: UInt32 in [0x0200_FFFF, 0x0201_0004, 0x8201_0000] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
        #expect(throws: MachineError.self) { try bus.writeByte(0, at: address) }
    }
    #expect(throws: MachineError.self) { try bus.readWord(at: 0x0201_0003) }
    #expect(throws: MachineError.self) { try bus.longRead(at: 0x0201_0002) }
    #expect(bus.interruptLevel == 0)
}

@Test(arguments: CPUModel.allCases) func brightnessHostAndGuestReset(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: brightnessROM(), model: model)
    for guest in [false, true] {
        try machine.bus.writeLong(.max, at: 0x0201_0000)
        try machine.bus.writeLong(0x1234_5678, at: NeXTBus.ramBase)
        try machine.bus.writeByte(0x1B, at: NeXTBus.videoBase)
        if guest {
            try machine.run(instructions: 1)
            #expect(machine.cpu.programCounter == 0x102)
        } else {
            try machine.reset()
        }
        #expect(try machine.bus.longRead(at: 0x0201_0000) == 0)
        #expect(try machine.bus.longRead(at: NeXTBus.ramBase) == 0x1234_5678)
        #expect(machine.bus.video[0] == 0x1B)
    }
}

@Test(arguments: CPUModel.allCases) func cpuExecutesBrightnessAccesses(model: CPUModel) throws {
    // MOVE.L #$12345678,brightness; MOVE.B #$AB,brightness+1;
    // MOVE.W #$CDEF,brightness+2; MOVE.L brightness,RAM; STOP #$2700.
    let program: [UInt8] = [
        0x23, 0xFC, 0x12, 0x34, 0x56, 0x78, 2, 1, 0, 0,
        0x13, 0xFC, 0, 0xAB, 2, 1, 0, 1,
        0x33, 0xFC, 0xCD, 0xEF, 2, 1, 0, 2,
        0x23, 0xF9, 2, 1, 0, 0, 4, 0, 0, 0,
        0x4E, 0x72, 0x27, 0
    ]
    let machine = try NeXTMachine(rom: brightnessROM(program), model: model)
    try machine.run(instructions: 10)
    #expect(machine.cpu.isStopped && machine.instructions == 5)
    #expect(try machine.bus.longRead(at: NeXTBus.ramBase) == 0x12AB_CDEF)
}