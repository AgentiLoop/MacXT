import Foundation
import Testing
@testable import MacXT

// Expected behaviour from Previous src/floppy.c 880–903 and 1213–1355 with no drive.
private func floppyROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

@Test func floppyStatusOn68040ReportsNoDrive() throws {
    var bus = try NeXTBus(rom: floppyROM(), model: .m68040)
    // The read the Rev 2.5 v66 ROM makes at $0100338C, through the $02100000 mirror.
    #expect(try bus.readByte(at: 0x0211_4108) == 0x04)
    #expect(try bus.readByte(at: 0x0201_4108) == 0x04)
    #expect(try bus.readByte(at: 0x0201_41D8) == 0x04) // mask $1E12F ignores bits 4, 6, 7
    try bus.writeByte(0xE0, at: 0x0201_4108)          // select, reset, eject: no drive
    #expect(try bus.readByte(at: 0x0201_4108) == 0x04)
    // The present 82077 exposes cold registers; command execution remains unsupported.
    #expect(try bus.readByte(at: 0x0201_4104) == 0)
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0201_4109) }
}

@Test func floppyColdRegistersAndAliases() throws {
    var bus = try NeXTBus(rom: floppyROM(), model: .m68040)
    let registers: [(UInt32, UInt8)] = [(0, 0x02), (1, 0xC0), (2, 0), (3, 3), (4, 0), (6, 0x41), (7, 0), (8, 4)]
    for (offset, expected) in registers {
        for base: UInt32 in [0x0201_4100, 0x0211_4100, 0x0201_41D0] {
            #expect(try bus.readByte(at: base + offset) == expected)
        }
    }
    #expect(try bus.readLong(at: 0x0201_4100) == 0x02C0_0003)
    for offset: UInt32 in 0...7 {
        #expect(throws: MachineError.self) { try bus.writeByte(0xFF, at: 0x0201_4100 + offset) }
    }
    try bus.writeByte(0xE0, at: 0x0201_4108)
    for (offset, expected) in registers {
        #expect(try bus.readByte(at: 0x0201_4100 + offset) == expected)
    }
    for address: UInt32 in [0x0201_4105, 0x0211_4105, 0x0201_41D5] {
        #expect(try bus.readByte(at: address) == 0)
        #expect(try bus.readByte(at: 0x0201_4104) == 0x80)
    }
    // Both controller and machine reset preserve MSR in the reference.
    try bus.writeByte(0x20, at: 0x0201_4108)
    #expect(try bus.readByte(at: 0x0201_4104) == 0x80)
    let machine = try NeXTMachine(rom: floppyROM(), model: .m68040)
    #expect(try machine.bus.readByte(at: 0x0201_4105) == 0)
    #expect(try machine.bus.readByte(at: 0x0201_4104) == 0x80)
    try machine.reset()
    #expect(try machine.bus.readByte(at: 0x0201_4104) == 0x80)
    #expect(try machine.bus.readLong(at: 0x0201_4100) == 0x02C0_0003)
}

@Test(arguments: [CPUModel.m68000, .m68020, .m68030])
func floppyAbsentOnCube030(model: CPUModel) throws {
    var bus = try NeXTBus(rom: floppyROM(), model: model)
    #expect(try bus.readByte(at: 0x0201_4108) == 0)
    try bus.writeByte(0xE0, at: 0x0201_4108)
    for address: UInt32 in [0x0201_4100, 0x0201_4104, 0x0201_4107] {
        #expect(throws: NeXTBusError(address: address, write: false)) { try bus.readByte(at: address) }
        #expect(throws: NeXTBusError(address: address, write: true)) { try bus.writeByte(0, at: address) }
    }
}
