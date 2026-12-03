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
    // The 82077 is present on 68040 cubes but not modeled yet.
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0201_4104) }
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0201_4109) }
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
