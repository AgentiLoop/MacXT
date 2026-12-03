import Foundation
import Testing
@testable import MacXT

// Previous src/cpu/memory.c 151–155 and 1161–1172: on every machine except the
// 68030 NeXT Computer, the 128 KiB device bank at $02000000 is mapped again at
// $02100000. Its I/O table decodes only the low 17 bits (src/ioMem.c line 17).
private func mirrorROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

@Test func deviceSpaceMirrorReachesSameRegisters() throws {
    var bus = try NeXTBus(rom: mirrorROM(), model: .m68040)
    // Memory timing: the write the Rev 2.5 v66 ROM makes at $01000150.
    try bus.writeByte(0x5A, at: 0x0210_6010)
    #expect(try bus.readByte(at: 0x0200_6010) == 0x5A)
    try bus.writeByte(0xC3, at: 0x0200_6014)
    #expect(try bus.readByte(at: 0x0210_6014) == 0xC3)
    // Board identity, SCR2, interrupt mask and video-DMA pointers through the mirror.
    #expect(try bus.readLong(at: 0x0210_C000) == bus.readLong(at: 0x0200_C000))
    try bus.writeByte(0x81, at: 0x0210_D003)
    #expect(try bus.readByte(at: 0x0200_D003) == 0x81)
    try bus.writeLong(0x0000_0003, at: 0x0210_7800)
    #expect(try bus.readLong(at: 0x0200_7800) == 3)
    try bus.writeLong(0x0B00_1234, at: 0x0210_4188)
    #expect(try bus.readLong(at: 0x0200_4188) == 0x0B00_1234)
    try bus.writeLong(0x0B00_5678, at: 0x0200_4180)
    #expect(try bus.readLong(at: 0x0210_4180) == 0x0B00_5678)
    // The mirror is the device bank only: BMAP and addresses beyond it stay unmapped.
    for address: UInt32 in [0x021C_0000, 0x0212_0000, 0x020F_FFFC] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
        #expect(throws: MachineError.self) { try bus.writeByte(0, at: address) }
    }
}

@Test(arguments: [CPUModel.m68000, .m68020, .m68030])
func deviceSpaceMirrorAbsentWithoutBMAP(model: CPUModel) throws {
    var bus = try NeXTBus(rom: mirrorROM(), model: model)
    try bus.writeByte(0x5A, at: 0x0200_6010)
    #expect(try bus.readByte(at: 0x0200_6010) == 0x5A)
    for address: UInt32 in [0x0210_6010, 0x0210_D003, 0x0210_4180] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
        #expect(throws: MachineError.self) { try bus.writeByte(0, at: address) }
    }
    #expect(throws: MachineError.self) { try bus.readLong(at: 0x0210_4180) }
    #expect(throws: MachineError.self) { try bus.writeLong(0, at: 0x0210_4180) }
}
