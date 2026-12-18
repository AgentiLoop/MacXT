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
    try bus.writeByte(0xFF, at: 0x0200_F002)
    #expect(try bus.readByte(at: 0x0200_F002) == 0x03) // only enable and loopback latch
    try bus.writeByte(0xAB, at: 0x0200_F003)
    #expect(try bus.readByte(at: 0x0200_F003) == 0) // command register is write-only
    try bus.writeByte(0xFF, at: 0x0200_F000)
    #expect(try bus.readByte(at: 0x0200_FFF0) == 0x88) // DMA enables, 16-byte alias
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_F008) }
    bus.resetDevices()
    #expect(try bus.longRead(at: 0x0200_F000) == 0)
}

@Test func printerCommandsReachNoPrinter() throws {
    var bus = try NeXTBus(rom: printerROM())
    try bus.writeByte(0x80, at: 0x0200_F001) // printer on: stored, nothing powers up
    #expect(try bus.readByte(at: 0x0200_F001) == 0x80)
    try bus.writeByte(0x02, at: 0x0200_F002)
    for code: UInt8 in [0x04, 0x07, 0x0F, 0xC2, 0xC4, 0xC5, 0xC7, 0xFF] {
        try command(&bus, code, 0xFFFF_FFFF)
    }
    #expect(try bus.longRead(at: 0x0200_F000) == 0x0080_0200)
    #expect(try bus.longRead(at: 0x0200_F004) == 0)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
}

@Test func printerLoopbackDataOverrunAndInterrupt() throws {
    var bus = try NeXTBus(rom: printerROM())
    try bus.writeLong(.max, at: 0x0200_7800)
    try command(&bus, 0xC4, 0x1234_5678) // interface disabled: ignored
    #expect(try bus.longRead(at: 0x0200_F000) == 0)
    try bus.writeByte(0x03, at: 0x0200_F002)
    try command(&bus, 0xC4, 0x1234_5678)
    #expect(try bus.longRead(at: 0x0200_F000) == 0x000C_03C4) // interrupt + data available
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0800)
    #expect(bus.interruptLevel == 3)
    try command(&bus, 0xE7, 0x0043_4F50)
    #expect(try bus.readByte(at: 0x0200_F001) == 0x0E) // overrun
    #expect(try bus.readByte(at: 0x0200_F003) == 0xE7)
    #expect(try bus.longRead(at: 0x0200_F004) == 0x0043_4F50)
    #expect(try bus.readByte(at: 0x0200_F001) == 0x0A) // reading clears data available only
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0800)
    try bus.writeByte(0x02, at: 0x0200_F001) // acknowledge overrun
    #expect(try bus.readByte(at: 0x0200_F001) == 0)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    try bus.writeByte(0x5A, at: 0x0200_F005) // a byte write replicates into the long
    #expect(try bus.longRead(at: 0x0200_F004) == 0x5A5A_5A5A)
}

@Test func printerLoopbackUnderrunAndInterfaceOff() throws {
    var bus = try NeXTBus(rom: printerROM())
    try bus.writeByte(0x03, at: 0x0200_F002)
    try command(&bus, 0x0F, 0)
    #expect(try bus.longRead(at: 0x0200_F000) == 0x2008_030F)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0800)
    try bus.writeByte(0x20, at: 0x0200_F000) // acknowledge underrun
    #expect(try bus.longRead(at: 0x0200_F000) == 0x0000_030F)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    try command(&bus, 0xC7, 1) // scanner data in: logged only
    try command(&bus, 0x55, 1) // unknown
    #expect(try bus.longRead(at: 0x0200_F000) == 0x0000_030F)
    #expect(throws: Printer.Unsupported.self) { try command(&bus, 0x07, 0) }
    try command(&bus, 0xC4, 7)
    try bus.writeByte(0x01, at: 0x0200_F002) // disabling the interface clears it all
    #expect(try bus.longRead(at: 0x0200_F000) == 0)
    #expect(try bus.longRead(at: 0x0200_F004) == 0)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
}

@Test func printerMirroredOn68040() throws {
    var bus = try NeXTBus(rom: printerROM(), model: .m68040)
    try bus.writeByte(0x03, at: 0x0210_F002)
    try bus.writeByte(0xC4, at: 0x0210_F003)
    try bus.writeLong(0xA5A5_0001, at: 0x0210_F004)
    #expect(try bus.longRead(at: 0x0200_F004) == 0xA5A5_0001)
}
