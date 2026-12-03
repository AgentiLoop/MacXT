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

// Previous enet_io / dma_enet_read_memory / dma_enet_write_memory with loopback.
@Test func ethernetLoopbackMovesAFrameByDMA() throws {
    var bus = try NeXTBus(rom: ethernetROM(), model: .m68030)
    let frame: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + (0..<54).map { UInt8($0) }
    for (index, byte) in frame.enumerated() { try bus.writeByte(byte, at: 0x0400_1000 + UInt32(index)) }
    try bus.writeByte(0x02, at: 0x0200_6005)                 // receive broadcast/multicast
    try bus.writeLong(0x0400_2000, at: 0x0200_4150)          // RX next
    try bus.writeLong(0x0400_2100, at: 0x0200_4154)          // RX limit
    try bus.writeLong(0x0001_0000, at: 0x0200_0150)          // RX enable
    try bus.writeLong(0x0400_1000, at: 0x0200_4110)          // TX next
    // Previous sends the DMA buffer minus 15 bytes (enet_io), so the buffer runs 15 past the frame.
    try bus.writeLong(0x8400_1000 + UInt32(frame.count + 15), at: 0x0200_4114) // TX limit + EOP
    try bus.writeLong(0x0001_0000, at: 0x0200_0110)          // TX enable
    try bus.writeByte(0x00, at: 0x0200_6006)                 // leave reset
    for _ in 0..<20_000 { try bus.tick() }
    #expect(try bus.readLong(at: 0x0200_0110) & 0x0900_0000 == 0x0800_0000) // TX complete, disabled
    #expect(try bus.readLong(at: 0x0200_0150) & 0x0800_0000 != 0)           // RX complete
    #expect(try bus.readLong(at: 0x0200_4140) == 0x0400_2000)               // RX saved next
    #expect(try bus.readLong(at: 0x0200_4144) == 0x0400_2040)               // RX saved limit: 64 bytes
    #expect(try bus.readByte(at: 0x0200_6002) & 0x80 != 0)                  // packet OK
    #expect(try bus.readByte(at: 0x0200_6000) & 0x20 != 0)                  // TX received
    for (index, byte) in frame.enumerated() { #expect(try bus.readByte(at: 0x0400_2000 + UInt32(index)) == byte) }
    #expect(try bus.readLong(at: 0x0200_7000) & 0x1800_0000 == 0x1800_0000) // both DMA interrupts
}

@Test func ethernetTransmitWithoutLoopbackCollides() throws {
    var bus = try NeXTBus(rom: ethernetROM(), model: .m68030)
    try bus.writeByte(0x02, at: 0x0200_6004)                 // disable loopback
    try bus.writeLong(0x0400_1000, at: 0x0200_4110)
    try bus.writeLong(0x8400_1040, at: 0x0200_4114)
    try bus.writeLong(0x0001_0000, at: 0x0200_0110)
    try bus.writeByte(0x00, at: 0x0200_6006)
    for _ in 0..<5_000 { try bus.tick() }
    #expect(try bus.readByte(at: 0x0200_6000) & 0x02 != 0)  // 16 collisions
}
