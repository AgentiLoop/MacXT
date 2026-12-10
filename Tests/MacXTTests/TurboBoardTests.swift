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

@Test(arguments: MachineSpeed.allCases) func tmcRegisters(speed: MachineSpeed) throws {
    var bus = try NeXTBus(rom: turboROM(), turbo: true, speed: speed)
    func advance(_ bus: inout NeXTBus, microseconds: Int) throws {
        let budget = bus.instructions(forMicroseconds: microseconds)
        #expect(budget == microseconds * 33 * speed.rawValue / 4)
        for _ in 0..<budget { try bus.tick() }
    }
    #expect(try bus.readLong(at: 0x0220_0010) == 0x0D17_038F)
    try bus.writeLong(.max, at: 0x0220_0010)
    #expect(try bus.readLong(at: 0x0220_0010) == 0xFFFF_FBFF) // no parity memory
    try bus.writeLong(.max, at: 0x0220_0000) // SCR1 is read only
    try bus.writeLong(.max, at: 0x0220_0004) // a register with no modelled effect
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
    // A non-turbo cube has no TMC: the identity and timing registers the turbo board
    // answers with read nothing. The window itself is swallowed on every 68040 board
    // (NeXTMachine.undecodedDeviceWindow), so it reads zero instead of bus-erroring.
    var cube = try NeXTBus(rom: turboROM())
    #expect(try cube.readLong(at: 0x0220_0010) == 0 && cube.readLong(at: 0x0220_0088) == 0)
    #expect(try cube.readByte(at: 0x0220_0000) == 0)
    // The 68030 board has no device mirror at all, so there the window is a bus error.
    var old = try NeXTBus(rom: turboROM(), model: .m68030)
    #expect(throws: MachineError.self) { try old.readByte(at: 0x0220_0000) }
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

@Test func machineTypesNameTheirBoards() throws {
    #expect(MachineType(color: false, turbo: false) == .cube && MachineType(color: true, turbo: false) == .colorStation)
    #expect(MachineType(color: false, turbo: true) == .cubeTurbo && MachineType(color: true, turbo: true) == .colorStationTurbo)
    let cube = try NeXTBus(rom: turboROM(), machine: .cubeTurbo)
    let station = try NeXTBus(rom: turboROM(), machine: .colorStationTurbo)
    #expect(cube.turbo && !cube.color && cube.video.count == 256 * 1024)
    #expect(station.turbo && station.color && station.video.count == 2 * 1024 * 1024)
    #expect(throws: MachineError.self) { try NeXTBus(rom: turboROM(), model: .m68030, machine: .cubeTurbo) }
}

// The turbo boards' Ethernet controller with no network attached.
@Test func turboEthernetRegisters() throws {
    var bus = try NeXTBus(rom: turboROM(), machine: .cubeTurbo)
    var plain = try NeXTBus(rom: turboROM())
    #expect(try bus.readByte(at: 0x0200_6000) == 0 && plain.readByte(at: 0x0200_6000) == 0x80)
    try bus.writeByte(0xFF, at: 0x0200_6001)
    try bus.writeByte(0xFF, at: 0x0200_6003)
    #expect(try bus.readByte(at: 0x0200_6001) == 0xBE && bus.readByte(at: 0x0200_6003) == 0xDF)
    #expect(try bus.readByte(at: 0x0200_6011) == 0xBE) // the block repeats every $10 bytes
    // Neither loopback nor twisted pair and no thin-wire network: the receive status bus-errors.
    #expect(throws: busError(0x0200_6002)) { try bus.readByte(at: 0x0200_6002) }
    try bus.writeByte(0x04, at: 0x0200_6004) // twisted pair: readable, and reported bad
    #expect(try bus.readByte(at: 0x0200_6002) == 0 && bus.readByte(at: 0x0200_6006) == 0xC0)
    try bus.writeByte(0x00, at: 0x0200_6006)
    #expect(try bus.readByte(at: 0x0200_6006) == 0x40 && bus.readByte(at: 0x0200_600E) == 0)
    // The receive channel's saved limit is also read at $02004050.
    try bus.writeLong(0x0400_2040, at: 0x0200_4144)
    #expect(try bus.readLong(at: 0x0200_4050) == 0x0400_2040)
}

@Test func turboEthernetLoopbackAndCollision() throws {
    var bus = try NeXTBus(rom: turboROM(), machine: .cubeTurbo)
    let frame: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + (0..<51).map { UInt8($0) } // 57 bytes
    for (index, byte) in frame.enumerated() { try bus.writeByte(byte, at: 0x0400_1000 + UInt32(index)) }
    try bus.writeByte(0x3E, at: 0x0200_6001)                 // transmit interrupts
    try bus.writeByte(0x80, at: 0x0200_6005)                 // receiver on: broadcast
    try bus.writeLong(0x0400_2000, at: 0x0200_4150)          // RX next
    try bus.writeLong(0x0400_2100, at: 0x0200_4154)          // RX limit
    try bus.writeLong(0x0001_0000, at: 0x0200_0150)          // RX enable
    try bus.writeLong(0x0400_1000, at: 0x0200_4110)          // TX next
    try bus.writeLong(0x8400_1000 + UInt32(frame.count), at: 0x0200_4114) // TX limit + EOP: no 15 spare bytes
    try bus.writeLong(0x0001_0000, at: 0x0200_0110)          // TX enable
    try bus.writeByte(0x82, at: 0x0200_6004)                 // transmitter on, loopback
    try bus.writeByte(0x00, at: 0x0200_6006)                 // leave reset
    for _ in 0..<20_000 { try bus.tick() }
    #expect(try bus.readByte(at: 0x0200_6002) & 0x80 != 0)   // packet OK
    #expect(try bus.readByte(at: 0x0200_6000) & 0xA0 == 0xA0) // ready, transmitted packet received
    for (index, byte) in frame.enumerated() { #expect(try bus.readByte(at: 0x0400_2000 + UInt32(index)) == byte) }
    // 57 bytes and the CRC are 61, padded to 64: the saved limit, and the next pointer
    // moved to the 16-byte boundary after it.
    #expect(try bus.readLong(at: 0x0200_4050) == 0x0400_2040 && bus.readByte(at: 0x0200_6007) == 0)
    #expect(try bus.readLong(at: 0x0200_7000) & 0x0400 != 0) // transmit interrupt

    // Without loopback nothing is on the wire: 16 collisions.
    try bus.writeByte(0xBE, at: 0x0200_6000)
    try bus.writeLong(0x0400_1000, at: 0x0200_4110)
    try bus.writeLong(0x8400_1040, at: 0x0200_4114)
    try bus.writeLong(0x0001_0000, at: 0x0200_0110)
    try bus.writeByte(0x84, at: 0x0200_6004)                 // transmitter on, twisted pair
    for _ in 0..<5_000 { try bus.tick() }
    #expect(try bus.readByte(at: 0x0200_6000) & 0x82 == 0x82)
}

// The turbo boards' monitor interface and floppy control byte.
@Test func turboKeyboardChipRevisionAndFloppyIdentity() throws {
    for (machine, revision, identity) in [(MachineType.cube, UInt32(0), [UInt8(0x03), 0x41]), (.cubeTurbo, 1, [0, 0xF0]),
                                          (.colorStationTurbo, 1, [0x03, 0xC0])] {
        var bus = try NeXTBus(rom: turboROM(), machine: machine)
        try bus.writeByte(0x02, at: 0x0200_E002) // enable
        try bus.writeByte(0xC5, at: 0x0200_E003) // access keyboard/mouse register
        try bus.writeLong(0xF000_0000, at: 0x0200_E004) // version of device 0
        #expect(try bus.readLong(at: 0x0200_E008) == 0x2000_0101 | revision << 16)
        #expect(try [bus.readByte(at: 0x0201_4103), bus.readByte(at: 0x0201_4106)] == identity)
    }
}
