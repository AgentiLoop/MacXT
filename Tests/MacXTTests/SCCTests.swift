import Foundation
import NeXTSerial
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// Expected behaviour of the Z8530 serial communications controller.
private func sccROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

private let controlA: UInt32 = 0x0201_8001, controlB: UInt32 = 0x0201_8000
private let dataA: UInt32 = 0x0201_8003

private func writeRegister(_ bus: inout NeXTBus, _ control: UInt32, _ register: UInt8, _ value: UInt8) throws {
    try bus.writeByte(register, at: control)
    try bus.writeByte(value, at: control)
}

private func readRegister(_ bus: inout NeXTBus, _ control: UInt32, _ register: UInt8) throws -> UInt8 {
    try bus.writeByte(register, at: control)
    return try bus.readByte(at: control)
}

@Test(arguments: CPUModel.allCases) func sccResetState(model: CPUModel) throws {
    var bus = try NeXTBus(rom: sccROM(), model: model)
    // RR0 after hardware reset: Tx buffer empty and Tx underrun.
    #expect(try bus.readByte(at: controlA) == 0x44)
    #expect(try bus.readByte(at: controlB) == 0x44)
    #expect(try readRegister(&bus, controlA, 1) == 0x06)
    #expect(try readRegister(&bus, controlA, 15) == 0xF8)
    #expect(try readRegister(&bus, controlA, 4) == 0) // unreadable register
    // The register pointer returns to 0 after each access.
    #expect(try bus.readByte(at: controlA) == 0x44)
    // The five registers are there once.
    for address: UInt32 in [0x0201_8005, 0x0201_8008, 0x0201_8201, 0x0201_9E01] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
    }
}

@Test func sccMirroredOn68040() throws {
    var bus = try NeXTBus(rom: sccROM(), model: .m68040)
    // The read the Rev 2.5 v66 ROM makes at $01003214.
    #expect(try bus.readByte(at: 0x0211_8001) == 0x44)
}

@Test func sccWriteRegistersAndClock() throws {
    var bus = try NeXTBus(rom: sccROM())
    try writeRegister(&bus, controlA, 12, 0x5A)
    try writeRegister(&bus, controlA, 13, 0xA5)
    #expect(try readRegister(&bus, controlA, 12) == 0x5A)
    #expect(try readRegister(&bus, controlA, 13) == 0xA5)
    #expect(try readRegister(&bus, controlB, 12) == 0)
    // Point-high command ($08) selects registers 8–15.
    try bus.writeByte(0x08 | 4, at: controlB)
    try bus.writeByte(0x77, at: controlB)
    #expect(try readRegister(&bus, controlB, 12) == 0x77)
    try bus.writeByte(0x15, at: 0x0201_8004)
    #expect(try bus.readByte(at: 0x0201_8004) == 0x15)
}

@Test func sccLoopbackReceiveAndInterrupt() throws {
    var bus = try NeXTBus(rom: sccROM())
    try bus.writeLong(0x0002_0000, at: 0x0200_7800) // unmask SCC
    try writeRegister(&bus, controlA, 14, 0x10)     // local loopback
    try writeRegister(&bus, controlA, 3, 0x01)      // receiver on
    try writeRegister(&bus, controlA, 1, 0x10)      // Rx interrupt on all characters
    try writeRegister(&bus, controlA, 9, 0x08)      // master interrupt enable
    try bus.writeByte(0x41, at: dataA)
    #expect(try bus.readByte(at: controlA) & 0x01 == 0x01)
    #expect(try readRegister(&bus, controlA, 3) == 0x20)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x0002_0000 != 0)
    #expect(bus.interruptLevel == 5)
    // Vector with status (channel B read, status low): A Rx → $0C.
    try writeRegister(&bus, controlA, 2, 0x40)
    #expect(try readRegister(&bus, controlB, 2) == 0x4C)
    #expect(try readRegister(&bus, controlA, 2) == 0x40)
    #expect(try bus.readByte(at: dataA) == 0x41)
    #expect(try bus.readByte(at: controlA) & 0x01 == 0)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x0002_0000 == 0)
    #expect(try readRegister(&bus, controlB, 2) == 0x46) // nothing pending
}

@Test func sccTransmitInterruptAndResets() throws {
    var bus = try NeXTBus(rom: sccROM())
    try writeRegister(&bus, controlA, 1, 0x02)
    try writeRegister(&bus, controlA, 9, 0x08)
    try bus.writeByte(0x55, at: dataA) // no loopback: byte leaves, Tx interrupt pends
    #expect(try readRegister(&bus, controlA, 3) == 0x10)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x0002_0000 != 0)
    try bus.writeByte(0x28, at: controlA) // reset pending Tx interrupt
    #expect(try readRegister(&bus, controlA, 3) == 0)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x0002_0000 == 0)
    try writeRegister(&bus, controlA, 12, 0x33)
    try writeRegister(&bus, controlA, 9, 0xC0) // hardware reset
    #expect(try readRegister(&bus, controlA, 1) == 0x06)
    #expect(try readRegister(&bus, controlA, 12) == 0x33) // time constant survives
    #expect(throws: SerialPorts.Unsupported.self) { try writeRegister(&bus, controlA, 1, 0x80) }
}

// Zilog Z8030/Z8530 Technical Manual (September 1986), §3.2.5 and §7.1.10.
// Compatibility checks run before replacing the reset implementation.
@Test(arguments: [controlA, controlB]) func sccChannelResetPreservesBaudRate(control: UInt32) throws {
    var bus = try NeXTBus(rom: sccROM())
    try writeRegister(&bus, control, 12, 0x35)
    try writeRegister(&bus, control, 13, 0xA7)
    try writeRegister(&bus, control, 15, 0)
    try writeRegister(&bus, control, 9, control == controlA ? 0x80 : 0x40)
    #expect(try readRegister(&bus, control, 12) == 0x35)
    #expect(try readRegister(&bus, control, 13) == 0xA7)
    #expect(try readRegister(&bus, control, 15) == 0xF8)
    #expect(try readRegister(&bus, control, 0) == 0x44)
    #expect(try readRegister(&bus, control, 1) == 0x06)
}

@Test func sccResetDisablesLoopbackAndInterrupts() throws {
    var bus = try NeXTBus(rom: sccROM())
    try writeRegister(&bus, controlA, 14, 0x10)
    try writeRegister(&bus, controlA, 1, 0xD2)
    try writeRegister(&bus, controlA, 9, 0xC0)
    try bus.writeByte(0x71, at: dataA)
    #expect(try readRegister(&bus, controlA, 0) & 1 == 0)
    #expect(try readRegister(&bus, controlA, 3) == 0)
    #expect(try bus.longRead(at: 0x0200_7000) & SerialPorts.interrupt == 0)
}

// §3.2.5: a channel reset affects only the selected channel. RR3 reports both.
@Test(arguments: [controlA, controlB]) func sccChannelResetKeepsOtherPendingInterrupt(control: UInt32) throws {
    var bus = try NeXTBus(rom: sccROM())
    try writeRegister(&bus, controlA, 1, 0x02)
    try writeRegister(&bus, controlB, 1, 0x02)
    try writeRegister(&bus, controlA, 9, 0x08)
    try bus.writeByte(0x41, at: dataA)
    try bus.writeByte(0x42, at: 0x0201_8002)
    #expect(try readRegister(&bus, controlA, 3) == 0x12)
    try writeRegister(&bus, control, 9, control == controlA ? 0x88 : 0x48)
    #expect(try readRegister(&bus, controlA, 3) == (control == controlA ? 0x02 : 0x10))
    #expect(try bus.longRead(at: 0x0200_7000) & SerialPorts.interrupt != 0)
}

@Test func sccHardwareResetClearsRegisterPointerAndPreservesOtherInterrupts() throws {
    var scc = SerialPorts()
    var interrupts: UInt32 = .max
    try scc.writeByte(12, at: controlA, interrupts: &interrupts)
    scc.reset(interrupts: &interrupts)
    #expect(scc.readByte(at: controlA, interrupts: &interrupts) == 0x44)
    #expect(interrupts == UInt32.max & ~SerialPorts.interrupt)
    #expect(!scc.transmitRequest)
}

// Software reset takes WR9 bits 4–2 from the command (§7.1.10), not the pin reset image.
@Test func sccSoftwareResetUsesProgrammedInterruptControl() throws {
    var bus = try NeXTBus(rom: sccROM())
    try writeRegister(&bus, controlA, 9, 0xDC)
    try writeRegister(&bus, controlA, 1, 0x02)
    try bus.writeByte(0x41, at: dataA)
    #expect(try bus.longRead(at: 0x0200_7000) & SerialPorts.interrupt != 0)
    #expect(try readRegister(&bus, controlB, 2) == 0x10)
    bus.resetDevices()
    try writeRegister(&bus, controlA, 1, 0x02)
    try bus.writeByte(0x42, at: dataA)
    #expect(try bus.longRead(at: 0x0200_7000) & SerialPorts.interrupt == 0)
    #expect(try readRegister(&bus, controlB, 2) == 0x08)
}
