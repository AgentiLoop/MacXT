import Foundation
import Testing
@testable import MacXT

// Expected behaviour from Previous src/ethernet.c (non-Turbo) with no network.
private func ethernetROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

@Test func ethernetRegistersThroughThe68040Mirror() throws {
    var bus = try NeXTBus(rom: ethernetROM(), model: .m68040)
    // The write the Rev 2.5 v66 ROM makes at $01007D42.
    try bus.writeByte(0x80, at: 0x0210_6006)
    #expect(try bus.readByte(at: 0x0200_6000) == 0x80) // transmitter ready
    #expect(try bus.readByte(at: 0x0200_6006) == 0x80)
    for (index, byte) in [0x00, 0x00, 0x0F, 0x12, 0x34, 0x56].enumerated() {
        try bus.writeByte(UInt8(byte), at: 0x0200_6008 + UInt32(index))
    }
    #expect(try bus.readByte(at: 0x0200_602B) == 0x12) // repeats every $20 bytes
    #expect(try bus.readByte(at: 0x0200_600F) == 0)
    try bus.writeByte(0xFF, at: 0x0200_6003)
    #expect(try bus.readByte(at: 0x0200_6003) == 0x9F)
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_6015) } // not in Previous's table
}

@Test func ethernetTransmitInterruptFollowsMask() throws {
    var bus = try NeXTBus(rom: ethernetROM(), model: .m68030)
    try bus.writeLong(0x0000_0400, at: 0x0200_7800)
    try bus.writeByte(0xFF, at: 0x0200_6001)
    #expect(try bus.readByte(at: 0x0200_6001) == 0xAF)
    #expect(try bus.readLong(at: 0x0200_7000) & 0x400 != 0) // ready & ready mask
    #expect(bus.interruptLevel == 3)
    try bus.writeByte(0x80, at: 0x0200_6000)                 // ready bit is read-only
    #expect(try bus.readByte(at: 0x0200_6000) == 0x80)
    try bus.writeByte(0x00, at: 0x0200_6001)
    #expect(try bus.readLong(at: 0x0200_7000) & 0x400 == 0)
}
