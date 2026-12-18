import NCR53C90SCSI
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// Expected behaviour of the NCR53C90 with no SCSI targets attached.
private func espROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

@Test func espDMAControlThroughThe68040Mirror() throws {
    var bus = try NeXTBus(rom: espROM(), model: .m68040)
    // The write the Rev 2.5 v66 ROM makes at $01003394.
    try bus.writeByte(0x80, at: 0x0211_4020)
    #expect(try bus.readByte(at: 0x0201_4020) == 0x80)
    try bus.writeByte(0x5A, at: 0x0201_4021)
    #expect(try bus.readByte(at: 0x0211_4021) == 0x5A)
    #expect(try bus.readByte(at: 0x0201_400C) == 0x01)
    try bus.writeByte(0x12, at: 0x0201_400B)
    #expect(try bus.readByte(at: 0x0201_400B) == 0x12) // 53C90A configuration 2
}

@Test func espSelectionTimesOutAndInterrupts() throws {
    var bus = try NeXTBus(rom: espROM(), model: .m68040)
    try bus.writeByte(0x20, at: 0x0201_4020)  // enable ESP interrupt
    try bus.writeLong(0x0000_1000, at: 0x0200_7800) // unmask INT_SCSI
    try bus.writeByte(0x03, at: 0x0201_4004)  // target 3
    try bus.writeByte(0x12, at: 0x0201_4002)  // FIFO
    #expect(try bus.readByte(at: 0x0201_4007) == 1)
    try bus.writeByte(0x42, at: 0x0201_4003)  // select with ATN
    #expect(try bus.readByte(at: 0x0201_4004) == 0x83) // INT, status phase
    #expect(try bus.longRead(at: 0x0200_7000) & 0x1000 != 0)
    #expect(bus.interruptLevel == 3)
    #expect(try bus.readByte(at: 0x0201_4006) == 0)
    #expect(try bus.readByte(at: 0x0201_4005) == 0x20) // disconnected; read clears
    #expect(try bus.readByte(at: 0x0201_4005) == 0)
    #expect(try bus.readByte(at: 0x0201_4004) == 0x03)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x1000 == 0)
}

@Test func espResetAndIllegalCommands() throws {
    var bus = try NeXTBus(rom: espROM(), model: .m68040)
    #expect(try bus.readByte(at: 0x0201_400B) == 0) // NCR53C90
    try bus.writeByte(0x02, at: 0x0201_4003)  // chip reset: stays queued until a NOP
    try bus.writeByte(0x10, at: 0x0201_4003)  // blocked
    #expect(try bus.readByte(at: 0x0201_4004) & 0x80 == 0)
    try bus.writeByte(0x00, at: 0x0201_4003)  // NOP releases it
    try bus.writeByte(0x10, at: 0x0201_4003)  // transfer info while disconnected
    #expect(try bus.readByte(at: 0x0201_4004) & 0x80 != 0)
    #expect(try bus.readByte(at: 0x0201_4005) == 0x40)
    try bus.writeByte(0x03, at: 0x0201_4003)  // SCSI bus reset interrupts
    #expect(try bus.readByte(at: 0x0201_4005) == 0x80)
    try bus.writeByte(0x40, at: 0x0201_4008)  // disable bus-reset reporting
    try bus.writeByte(0x03, at: 0x0201_4003)
    #expect(try bus.readByte(at: 0x0201_4004) & 0x80 == 0)
    try bus.writeByte(0x34, at: 0x0201_4000)
    try bus.writeByte(0x12, at: 0x0201_4001)
    try bus.writeByte(0x80, at: 0x0201_4003)  // DMA NOP loads the counter
    #expect(try bus.readByte(at: 0x0201_4000) == 0x34)
    #expect(try bus.readByte(at: 0x0201_4001) == 0x12)
    try bus.writeByte(0x02, at: 0x0201_4020)  // DMA control reset bit resets the chip
    #expect(try bus.readByte(at: 0x0201_4001) == 0)
    #expect(throws: ESP.Unsupported.self) { try bus.writeByte(0x40, at: 0x0201_4003) }
}
