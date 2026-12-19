import NeXTPrinterInterface
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// Expected behaviour of the printer interface with no printer connected.
private func printerROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

private func command(_ bus: inout NeXTBus, _ command: UInt8, _ data: UInt32) throws {
    try bus.writeByte(command, at: 0x0200_F003)
    try bus.writeLong(data, at: 0x0200_F004)
}

@Test(arguments: CPUModel.allCases) func printerRegistersAfterReset(model: CPUModel) throws {
    var bus = try NeXTBus(rom: printerROM(), model: model)
    #expect(try bus.longRead(at: 0x0200_F000) == 0)
    #expect(try bus.longRead(at: 0x0200_F004) == 0)
    for lane: UInt32 in 0..<4 { try bus.writeByte(0xFF, at: 0x0200_F000 + lane) }
    // Kept: the printer's power (byte 1, bit 7) and the line's enable (byte 2, bit 1).
    #expect(try bus.longRead(at: 0x0200_F000) == 0x0080_0200)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    // Eight registers, once.
    for address: UInt32 in [0x0200_F008, 0x0200_F010, 0x0200_FFF0] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
    }
    bus.resetDevices()
    #expect(try bus.longRead(at: 0x0200_F000) == 0)
}

// NeXT's driver looking for its printer (np_power_on): the line off and on, the power on,
// command $FF, command 4 and forty looks for an answer; then off again.
@Test func printerCommandsReachNoPrinter() throws {
    var bus = try NeXTBus(rom: printerROM())
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x00, at: 0x0200_F002)
    try bus.writeByte(0x02, at: 0x0200_F002)
    try bus.writeByte(0x80, at: 0x0200_F001)
    #expect(try bus.longRead(at: 0x0200_F000) == 0x0080_0200)
    try command(&bus, 0xFF, 0xFFFF_FFFF)
    try command(&bus, 0x04, 0)
    for _ in 0..<40 {
        let status = try bus.longRead(at: 0x0200_F000)
        #expect(status & 0x0800 == 0)        // the line is not busy
        #expect(status & 0x0006_0000 == 0)   // nothing received
    }
    #expect(try bus.longRead(at: 0x0200_F004) == 0)
    #expect(try bus.longRead(at: 0x0200_7000) == 0 && bus.interruptLevel == 0)
    try bus.writeByte(0x00, at: 0x0200_F001)
    try bus.writeByte(0x00, at: 0x0200_F002)
    #expect(try bus.longRead(at: 0x0200_F000) == 0)
    // The data register takes a long.
    #expect(throws: Printer.Unsupported.self) { try bus.writeByte(0x5A, at: 0x0200_F005) }
}

@Test func printerMirroredOn68040() throws {
    var bus = try NeXTBus(rom: printerROM(), model: .m68040)
    try bus.writeByte(0x02, at: 0x0210_F002)
    try bus.writeByte(0x04, at: 0x0210_F003)
    try bus.writeLong(0, at: 0x0210_F004)
    #expect(try bus.longRead(at: 0x0200_F000) == 0x0000_0200)
}
