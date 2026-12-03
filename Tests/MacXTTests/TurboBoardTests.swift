import Foundation
import Testing
@testable import MacXT

private func turboROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x102, with: [0x4E, 0x70])
    return rom
}

private func busError(_ address: UInt32, write: Bool = false) -> NeXTBusError {
    NeXTBusError(address: address, write: write)
}

@Test func turboIdentityAndMemoryMap() throws {
    var cube = try NeXTBus(rom: turboROM(), turbo: true)
    var station = try NeXTBus(rom: turboROM(), machine: .colorStation, turbo: true)
    // SCR1 and its second copy report system type 4; the TMC holds the full identity.
    #expect(try cube.readLong(at: 0x0200_C000) == 0x0000_4000 && cube.readLong(at: 0x0200_C800) == 0x0000_4000)
    #expect(try station.readLong(at: 0x0200_C000) == 0xF000_4000)
    #expect(try cube.readLong(at: 0x0220_0000) == 0x0FFF_8FDF)
    #expect(try station.readLong(at: 0x0220_0000) == 0xFFFF_5FDF)
    #expect(try cube.readLong(at: 0x0200_D000) == 0x0000_1080)

    // Four 32 MiB banks, which cover the non-turbo video address.
    try cube.writeByte(0x5A, at: 0x0BFF_FFFF)
    try cube.writeByte(0xA5, at: 0x0B00_0000)
    #expect(try cube.readByte(at: 0x0BFF_FFFF) == 0x5A && cube.readByte(at: 0x0B00_0000) == 0xA5)
    #expect(cube.ram.count == 128 * 1024 * 1024 && cube.video[0] == 0)

    // Video memory repeats from $0C000000 through $0CFFFFFF.
    try cube.writeByte(0x1B, at: 0x0C00_0000)
    #expect(try cube.readByte(at: 0x0C04_0000) == 0x1B && cube.readByte(at: 0x0CFC_0000) == 0x1B)
    try station.writeWord(0xF0A0, at: 0x0C00_0000)
    #expect(try station.readWord(at: 0x0C20_0000) == 0xF0A0 && station.readByte(at: 0x0C04_0000) == 0)

    // Nothing at the write-function aliases, the NBIC, the BMAP or past video memory.
    for address: UInt32 in [0x0D00_0000, 0x1000_0000, 0x0202_0000, 0x020C_0000] {
        #expect(throws: busError(address)) { try cube.readByte(at: address) }
        #expect(throws: busError(address, write: true)) { try station.writeByte(0, at: address) }
    }
    // The cube keeps NextBus: empty board space is a bus error, its slot registers answer.
    #expect(throws: busError(0x2000_0000)) { try cube.readByte(at: 0x2000_0000) }
    #expect(try cube.readByte(at: 0xF0FF_FFEC) == 0)
    #expect(throws: busError(0xF0FF_FFEC)) { try station.readByte(at: 0xF0FF_FFEC) }

    // Mask bits $C22E7600 are always enabled and read back as zero.
    try cube.writeLong(.max, at: 0x0200_7800)
    #expect(try cube.readLong(at: 0x0200_7800) == 0x3DD1_89FF)
    try cube.writeLong(0, at: 0x0200_7800)
    #expect(try cube.readLong(at: 0x0200_7800) == 0)
}

@Test func turboNeeds68040() {
    #expect(throws: MachineError.self) { try NeXTBus(rom: turboROM(), model: .m68030, turbo: true) }
}

@Test func turboVideoRowsAreUnpadded() throws {
    var cube = try NeXTBus(rom: turboROM(), turbo: true)
    try cube.writeByte(0xC0, at: 0x0C00_0000 + 280) // first pixel of the second row, black
    let mono = cube.rgbaFrame()
    #expect(Array(mono[(1120 * 4)..<(1120 * 4 + 4)]) == [0, 0, 0, 255])
    #expect(Array(mono[0..<4]) == [255, 255, 255, 255])

    var station = try NeXTBus(rom: turboROM(), machine: .colorStation, turbo: true)
    try station.writeWord(0x0F00, at: 0x0C00_0000 + 1120 * 2)
    let color = station.rgbaFrame()
    #expect(Array(color[(1120 * 4)..<(1120 * 4 + 4)]) == [0, 255, 0, 255])
}

@Test func tmcRegisters() throws {
    var bus = try NeXTBus(rom: turboROM(), turbo: true)
    func advance(_ bus: inout NeXTBus, microseconds: Int) throws {
        for _ in 0..<NeXTBus.instructions(forMicroseconds: microseconds) { try bus.tick() }
    }
    #expect(try bus.readLong(at: 0x0220_0010) == 0x0D17_038F)
    try bus.writeLong(.max, at: 0x0220_0010)
    #expect(try bus.readLong(at: 0x0220_0010) == 0xFFFF_FBFF) // no parity memory
    try bus.writeLong(.max, at: 0x0220_0000) // SCR1 is read only
    try bus.writeLong(.max, at: 0x0220_0004) // not implemented by Previous
    #expect(try bus.readLong(at: 0x0220_0000) == 0x0FFF_8FDF && bus.readLong(at: 0x0220_0004) == 0)
    #expect(try bus.readLong(at: 0x0220_0088) == 0x3104_8118 && bus.readLong(at: 0x0220_008C) == 0x1043_0340)

    try bus.writeLong(0, at: 0x0200_7800) // only the always-enabled interrupts
    try bus.writeLong(1, at: 0x0220_0020)
    #expect(try bus.readLong(at: 0x0220_0020) == 1 && bus.interruptLevel == 7)
    try bus.writeLong(0, at: 0x0220_0020)
    #expect(bus.interruptLevel == 0)

    // Video interrupt: enabled by bit 1, pending in bit 0, cleared by writing bit 0.
    try advance(&bus, microseconds: 20_000)
    #expect(try bus.readLong(at: 0x0200_7000) == 0)
    try bus.writeByte(0x06, at: 0x0220_0080)
    try advance(&bus, microseconds: 15_000)
    #expect(try bus.readByte(at: 0x0220_0080) == 0x07 && bus.readLong(at: 0x0200_7000) == 0x2000)
    #expect(bus.interruptLevel == 3)
    try bus.writeByte(0x07, at: 0x0220_0080)
    #expect(try bus.readByte(at: 0x0220_0080) == 0x06 && bus.readLong(at: 0x0200_7000) == 0)

    bus.resetDevices()
    #expect(try bus.readLong(at: 0x0220_0010) == 0x0D17_038F && bus.readByte(at: 0x0220_0080) == 0)
    // A non-turbo cube has no TMC.
    var cube = try NeXTBus(rom: turboROM())
    #expect(throws: MachineError.self) { try cube.readByte(at: 0x0220_0000) }
}

@Test func adbControllerWithoutDevices() throws {
    var bus = try NeXTBus(rom: turboROM(), turbo: true)
    try bus.writeLong(0x04, at: 0x0220_8008) // unmask the access interrupt
    try bus.writeLong(0x2C, at: 0x0220_8030) // talk, device 2, register 0
    try bus.writeLong(0x04, at: 0x0220_8020) // transmit: nothing answers
    #expect(try bus.readLong(at: 0x0220_8028) == 0x04) // timeout
    #expect(try bus.readLong(at: 0x0220_8000) == 0x04 && bus.readByte(at: 0x0220_8003) == 0x04)
    #expect(try bus.readLong(at: 0x0200_7000) == 0x2000)
    try bus.writeLong(0x04, at: 0x0220_8000) // acknowledge
    #expect(try bus.readLong(at: 0x0220_8000) == 0 && bus.readLong(at: 0x0200_7000) == 0)

    try bus.writeLong(0x08, at: 0x0220_8020) // bus reset raises its own interrupt bit
    #expect(try bus.readLong(at: 0x0220_8000) == 0x08 && bus.readLong(at: 0x0200_7000) == 0)
    try bus.writeLong(0x0C, at: 0x0220_8010) // set interrupt bits directly
    #expect(try bus.readLong(at: 0x0220_8000) == 0x0C && bus.readLong(at: 0x0200_7000) == 0x2000)

    try bus.writeLong(0x1FF, at: 0x0220_8038)
    try bus.writeLong(0x1234_5678, at: 0x0220_8080)
    try bus.writeLong(0x9ABC_DEF0, at: 0x0220_8088)
    try bus.writeLong(0x03, at: 0x0220_8018)
    #expect(try bus.readLong(at: 0x0220_8038) == 0x7F && bus.readLong(at: 0x0220_8018) == 0x03)
    #expect(try bus.readLong(at: 0x0220_8080) == 0x1234_5678 && bus.readWord(at: 0x0220_808A) == 0xDEF0)

    // Registers that do not exist and narrow writes are bus errors.
    #expect(throws: busError(0x0220_8004)) { try bus.readByte(at: 0x0220_8004) }
    #expect(throws: busError(0x0220_8004, write: true)) { try bus.writeLong(0, at: 0x0220_8004) }
    #expect(throws: busError(0x0220_8008, write: true)) { try bus.writeByte(0, at: 0x0220_8008) }
    bus.resetDevices()
    #expect(try bus.readLong(at: 0x0220_8008) == 0 && bus.readLong(at: 0x0220_8028) == 0)
}

@Test(arguments: [false, true]) func scsiDMAFlushAndClearComplete(turbo: Bool) throws {
    var bus = try NeXTBus(rom: turboROM(), turbo: turbo)
    for offset: UInt32 in 0..<16 { try bus.writeByte(0xFF, at: NeXTBus.ramBase + offset) }
    try bus.writeLong(NeXTBus.ramBase, at: 0x0200_4010)     // next
    try bus.writeLong(NeXTBus.ramBase + 16, at: 0x0200_4014) // limit
    try bus.writeLong(0x0005_0000, at: 0x0200_0010)          // enable, device to memory
    try bus.writeByte(0x04, at: 0x0201_4020)                 // flush strobe
    try bus.tick()
    // A turbo board flushes a whole zero-padded burst, the others one long word.
    #expect(try bus.readLong(at: 0x0200_4010) == NeXTBus.ramBase + (turbo ? 16 : 4))
    #expect(try bus.readLong(at: NeXTBus.ramBase) == 0)
    #expect(try bus.readLong(at: NeXTBus.ramBase + 12) == (turbo ? 0 : .max))
    guard turbo else { return }
    // The burst reached the limit: complete, disabled, interrupt. A turbo board clears
    // COMPLETE although the channel is no longer enabled.
    #expect(try bus.readLong(at: 0x0200_0010) == 0x0800_0000)
    #expect(try bus.readLong(at: 0x0200_7000) == 0x0400_0000)
    try bus.writeLong(0x0008_0000, at: 0x0200_0010)
    #expect(try bus.readLong(at: 0x0200_0010) == 0 && bus.readLong(at: 0x0200_7000) == 0)
}
