import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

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
    // SCR1 has 4 where the other boards have their type: the ROM then takes the memory
    // controller's register for it. The slot ID register reads slot 0.
    #expect(try cube.longRead(at: 0x0200_C000) == 0x0000_4000 && cube.longRead(at: 0x0200_C800) == 0)
    #expect(try station.longRead(at: 0x0200_C000) == 0x0000_4000)
    #expect(try cube.longRead(at: 0x0220_0000) == 0x0000_8017)
    #expect(try station.longRead(at: 0x0220_0000) == 0x0000_5017)
    // SCR2 at reset: the ROM's "vmode" bit on the colour board, nothing on the cube.
    #expect(try cube.longRead(at: 0x0200_D000) == 0 && station.longRead(at: 0x0200_D000) == 0x0000_1000)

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

    // The interrupt mask is a plain register, as on the other boards.
    try cube.writeLong(.max, at: 0x0200_7800)
    #expect(try cube.longRead(at: 0x0200_7800) == .max)
    try cube.writeLong(0, at: 0x0200_7800)
    #expect(try cube.longRead(at: 0x0200_7800) == 0)
}

@Test(arguments: CPUModel.allCases) func turboAcceptsAvailableCPU(model: CPUModel) throws {
    _ = try NeXTBus(rom: turboROM(), model: model, turbo: true)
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
        let budget = bus.instructions(forMicroseconds: microseconds)
        #expect(budget == (microseconds * NeXTBus.cpuFrequencyMHz(turbo: true) + 3) / 4)
        for _ in 0..<budget { try bus.tick() }
    }
    #expect(try bus.longRead(at: 0x0220_0010) == 0)
    try bus.writeLong(.max, at: 0x0220_0010)
    #expect(try bus.longRead(at: 0x0220_0010) == 0xFFFF_FBFF) // no parity memory
    try bus.writeLong(.max, at: 0x0220_0000) // SCR1 is read only
    try bus.writeLong(.max, at: 0x0220_0004) // a register with no modelled effect
    #expect(try bus.longRead(at: 0x0220_0000) == 0x0000_8017 && bus.longRead(at: 0x0220_0004) == 0)
    #expect(try bus.longRead(at: 0x0220_0088) == 1120 / 4 && bus.longRead(at: 0x0220_008C) == 832)

    try bus.writeLong(0x8000_2000, at: 0x0200_7800) // the NMI and the video interrupt
    try bus.writeLong(1, at: 0x0220_0020)
    #expect(try bus.longRead(at: 0x0220_0020) == 1 && bus.interruptLevel == 7)
    try bus.writeLong(0, at: 0x0220_0020)
    #expect(bus.interruptLevel == 0)

    // Video interrupt: enabled by bit 1, pending in bit 0, cleared by writing bit 0.
    try advance(&bus, microseconds: 20_000)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    try bus.writeByte(0x06, at: 0x0220_0080)
    try advance(&bus, microseconds: 15_000)
    #expect(try bus.readByte(at: 0x0220_0080) == 0x07 && bus.longRead(at: 0x0200_7000) == 0x2000)
    #expect(bus.interruptLevel == 3)
    try bus.writeByte(0x07, at: 0x0220_0080)
    #expect(try bus.readByte(at: 0x0220_0080) == 0x06 && bus.longRead(at: 0x0200_7000) == 0)

    bus.resetDevices()
    #expect(try bus.longRead(at: 0x0220_0010) == 0 && bus.readByte(at: 0x0220_0080) == 0)
    // A non-turbo cube has no TMC: the identity and timing registers the turbo board
    // answers with read nothing. The window itself is swallowed on every 68040 board
    // (NeXTMachine.undecodedDeviceWindow), so it reads zero instead of bus-erroring.
    var cube = try NeXTBus(rom: turboROM())
    #expect(try cube.longRead(at: 0x0220_0010) == 0 && cube.longRead(at: 0x0220_0088) == 0)
    #expect(try cube.readByte(at: 0x0220_0000) == 0)

}

// The turbo boards' ADB controller as the ROM and the kernel drive it, with nothing on the
// bus: a reset and a command each report that they are done, and no device answers.
@Test func adbControllerWithoutDevices() throws {
    var bus = try NeXTBus(rom: turboROM(), turbo: true)
    try bus.writeLong(0, at: 0x0220_8018)    // configuration
    try bus.writeLong(0, at: 0x0220_8008)    // mask
    try bus.writeLong(0x08, at: 0x0220_8020) // reset the bus
    #expect(try bus.longRead(at: 0x0220_8000) == 0x08)
    try bus.writeLong(0x08, at: 0x0220_8000) // a written 1 clears the event
    #expect(try bus.longRead(at: 0x0220_8000) == 0)

    try bus.writeLong(0x2F, at: 0x0220_8030) // talk, address 2, register 3
    try bus.writeLong(0, at: 0x0220_8038)
    try bus.writeLong(0x04, at: 0x0220_8020) // send: nothing answers
    #expect(try bus.longRead(at: 0x0220_8000) == 0x04 && bus.readByte(at: 0x0220_8003) == 0x04)
    #expect(try bus.longRead(at: 0x0220_8028) == 0) // no data, no service request, not busy
    try bus.writeLong(0x04, at: 0x0220_8000)
    #expect(try bus.longRead(at: 0x0220_8000) == 0)
    try bus.writeLong(0x10, at: 0x0220_8020) // what the poll routine writes
    #expect(try bus.longRead(at: 0x0200_7000) == 0) // no interrupt: the mask was never set

    // Registers that are not there answer nothing; a byte write and a control bit the
    // software never sets stop the machine.
    #expect(throws: busError(0x0220_8004)) { try bus.readByte(at: 0x0220_8004) }
    #expect(throws: busError(0x0220_8004, write: true)) { try bus.writeLong(0, at: 0x0220_8004) }
    #expect(throws: (any Error).self) { try bus.writeByte(0, at: 0x0220_8008) }
    #expect(throws: (any Error).self) { try bus.writeLong(0x01, at: 0x0220_8020) }
    bus.resetDevices()
    #expect(try bus.longRead(at: 0x0220_8000) == 0)
    // The other boards have no such controller.
    var cube = try NeXTBus(rom: turboROM())
    #expect(try cube.longRead(at: 0x0220_8000) == 0)
}

@Test(arguments: [false, true]) func scsiDMAFlushAndClearComplete(turbo: Bool) throws {
    var bus = try NeXTBus(rom: turboROM(), turbo: turbo)
    for offset: UInt32 in 0..<16 { try bus.writeByte(0xFF, at: NeXTBus.ramBase + offset) }
    try bus.writeLong(NeXTBus.ramBase, at: 0x0200_4010)     // next
    try bus.writeLong(NeXTBus.ramBase + 16, at: 0x0200_4014) // limit
    try bus.writeLong(0x0005_0000, at: 0x0200_0010)          // enable, device to memory
    try bus.writeByte(0x04, at: 0x0201_4020)                 // flush strobe
    try bus.tick()
    // A turbo board's flush writes the rest of the line, zero-padded; the others' one long.
    #expect(try bus.longRead(at: 0x0200_4010) == NeXTBus.ramBase + (turbo ? 16 : 4))
    #expect(try bus.longRead(at: NeXTBus.ramBase) == 0)
    #expect(try bus.longRead(at: NeXTBus.ramBase + 12) == (turbo ? 0 : .max))
    guard turbo else { return }
    // The line reached the limit: complete, disabled, interrupt. CLRCOMPLETE does not clear
    // a stopped channel; RESET does.
    #expect(try bus.longRead(at: 0x0200_0010) == 0x0C00_0000)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0400_0000)
    try bus.writeLong(0x0008_0000, at: 0x0200_0010)
    #expect(try bus.longRead(at: 0x0200_0010) == 0x0800_0000)
    try bus.writeLong(0x0010_0000, at: 0x0200_0010)
    #expect(try bus.longRead(at: 0x0200_0010) == 0 && bus.longRead(at: 0x0200_7000) == 0)
}

@Test func machineTypesNameTheirBoards() throws {
    #expect(MachineType(color: false, turbo: false) == .cube && MachineType(color: true, turbo: false) == .colorStation)
    #expect(MachineType(color: false, turbo: true) == .cubeTurbo && MachineType(color: true, turbo: true) == .colorStationTurbo)
    let cube = try NeXTBus(rom: turboROM(), machine: .cubeTurbo)
    let station = try NeXTBus(rom: turboROM(), machine: .colorStationTurbo)
    #expect(cube.turbo && !cube.color && cube.video.count == 256 * 1024)
    #expect(station.turbo && station.color && station.video.count == 2 * 1024 * 1024)

}

// The turbo boards' Ethernet controller with no network attached.
@Test func turboEthernetRegisters() throws {
    var bus = try NeXTBus(rom: turboROM(), machine: .cubeTurbo)
    var plain = try NeXTBus(rom: turboROM())
    // A written 1 clears ready too on these boards; the MB8795B's ready is only read.
    #expect(try bus.readByte(at: 0x0200_6000) == 0x80 && plain.readByte(at: 0x0200_6000) == 0x80)
    try bus.writeByte(0xFF, at: 0x0200_6000)
    try plain.writeByte(0xFF, at: 0x0200_6000)
    #expect(try bus.readByte(at: 0x0200_6000) == 0 && plain.readByte(at: 0x0200_6000) == 0x80)
    // The masks NeXT's kernels write are kept as written.
    try bus.writeByte(0x8E, at: 0x0200_6001)
    try bus.writeByte(0x41, at: 0x0200_6003)
    #expect(try bus.readByte(at: 0x0200_6001) == 0x8E && bus.readByte(at: 0x0200_6003) == 0x41)
    // Neither loopback nor twisted pair, and nothing on the other connector: the receive
    // status is not answered, which is what the ROM's probe finds.
    #expect(throws: busError(0x0200_6002)) { try bus.readByte(at: 0x0200_6002) }
    try bus.writeByte(0x04, at: 0x0200_6004) // twisted pair: answered, and reported to have no link
    #expect(try bus.readByte(at: 0x0200_6002) == 0 && bus.readByte(at: 0x0200_6006) == 0x40)
    try bus.writeByte(0x00, at: 0x0200_6006)
    #expect(try bus.readByte(at: 0x0200_6006) == 0x40 && bus.readByte(at: 0x0200_600E) == 0)
    // The receive channel's saved limit is also read at $02004050.
    try bus.writeLong(0x0400_2040, at: 0x0200_4144)
    #expect(try bus.longRead(at: 0x0200_4050) == 0x0400_2040)
}

@Test func turboEthernetLoopbackAndCollision() throws {
    var bus = try NeXTBus(rom: turboROM(), machine: .cubeTurbo)
    let frame: [UInt8] = [0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF] + (0..<51).map { UInt8($0) } // 57 bytes
    for (index, byte) in frame.enumerated() { try bus.writeByte(byte, at: 0x0400_1000 + UInt32(index)) }
    try bus.writeByte(0x3E, at: 0x0200_6001)                 // transmit interrupts
    try bus.writeByte(0x82, at: 0x0200_6005)                 // receiver on, as the ROM's test sets it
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
    #expect(try bus.longRead(at: 0x0200_4050) == 0x0400_2040 && bus.readByte(at: 0x0200_6007) == 0)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x0400 != 0) // transmit interrupt

    // Without loopback and without a network the frame goes to nobody: ready again, no error.
    try bus.writeByte(0xFF, at: 0x0200_6000)
    try bus.writeLong(0x0400_1000, at: 0x0200_4110)
    try bus.writeLong(0x8400_1040, at: 0x0200_4114)
    try bus.writeLong(0x0001_0000, at: 0x0200_0110)
    try bus.writeByte(0x84, at: 0x0200_6004)                 // transmitter on, twisted pair
    for _ in 0..<bus.instructions(forMicroseconds: 1500) { try bus.tick() }
    #expect(try bus.readByte(at: 0x0200_6000) & 0x82 == 0x80)
}

// The turbo boards' monitor: their kernel asks for its revision (command $C5, word $F0000000)
// and takes bits 23 to 16 of the answer; a kernel on the other boards does not ask.
@Test func turboKeyboardChipRevision() throws {
    for (machine, revision) in [(MachineType.cube, UInt32(0)), (.cubeTurbo, 1), (.colorStationTurbo, 1)] {
        var bus = try NeXTBus(rom: turboROM(), machine: machine)
        try bus.writeByte(0x02, at: 0x0200_E002) // enable
        try bus.writeByte(0xC5, at: 0x0200_E003)
        try bus.writeLong(0xF000_0000, at: 0x0200_E004)
        #expect(try bus.longRead(at: 0x0200_E008) == revision << 16)
    }
}
