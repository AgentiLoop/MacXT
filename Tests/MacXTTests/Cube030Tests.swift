import Foundation
import Testing
@testable import MacXT

// What the 68030 board's ROM (Rev 1.0 v43) and NeXTSTEP 3.3's kernel ask of the board
// before the first program runs, each found by running them: the ROM's tests of the FPU
// and of the SCC with its DMA channel, and the kernel's floppy select.

private func cube030ROM(_ program: [UInt8] = [0x4E, 0x72, 0x27, 0x00]) -> Data {
    var rom = [UInt8](repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<(0x100 + program.count), with: program)
    return Data(rom)
}

private let sccCSR: UInt32 = 0x0200_00C0, sccPointers: UInt32 = 0x0200_40C0
private let sccControlA: UInt32 = 0x0201_8001, sccDataA: UInt32 = 0x0201_8003
private let sccDMAInterrupt: UInt32 = 0x0020_0000

/// FNOP; STOP #$2700. Without a coprocessor FNOP is a line F exception.
@Test(arguments: CPUModel.allCases) func boardsHaveFloatingPoint(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: cube030ROM([0xF2, 0x80, 0x00, 0x00, 0x4E, 0x72, 0x27, 0x00]), model: model)
    try machine.run(instructions: 10)
    #expect(machine.instructions == 2)
    #expect(machine.cpu.isStopped)
}

/// The ROM resets a channel with MOVE.B #$10 and enables one with MOVE.B #1, and reads
/// the enable bit back from the same byte.
@Test func cube030DMAStatusAndCommandsAreTheFirstCSRByte() throws {
    var bus = try NeXTBus(rom: cube030ROM(), model: .m68030)
    try bus.writeByte(0x01, at: sccCSR)
    #expect(try bus.readByte(at: sccCSR) == 0x01)
    #expect(try bus.readLong(at: sccCSR) == 0x0100_0000)
    try bus.writeByte(0x10, at: sccCSR)
    #expect(try bus.readByte(at: sccCSR) == 0)
    // The 68040 boards keep their long registers.
    var cube = try NeXTBus(rom: cube030ROM())
    #expect(throws: MachineError.self) { try cube.writeByte(0x01, at: sccCSR) }
    #expect(throws: MachineError.self) { try cube.readByte(at: sccCSR) }
}

/// The ROM's SCC test: channel A in local loopback asks the DMA controller for what it
/// transmits. The same device time moves the bytes at every Super Charger speed.
@Test(arguments: MachineSpeed.allCases) func cube030SCCTransmitsFromDMA(speed: MachineSpeed) throws {
    var bus = try NeXTBus(rom: cube030ROM(), model: .m68030, speed: speed)
    let buffer = NeXTBus.ramBase + 0x100
    try bus.writeByte(0x40, at: buffer)
    try bus.writeByte(0x41, at: buffer + 1)
    try bus.writeLong(sccDMAInterrupt, at: 0x0200_7800)
    try bus.writeByte(14, at: sccControlA)
    try bus.writeByte(0x11, at: sccControlA) // WR14: local loopback
    try bus.writeByte(0x30, at: sccCSR) // reset, initialize buffers
    try bus.writeLong(buffer, at: sccPointers)
    try bus.writeLong(buffer + 2, at: sccPointers + 4)
    try bus.writeByte(0x01, at: sccCSR) // enable, memory to device
    #expect(try bus.readByte(at: sccControlA) & 1 == 0)
    try bus.writeByte(1, at: sccControlA)
    try bus.writeByte(0xC0, at: sccControlA) // WR1: DMA request on transmit
    try bus.advance(instructions: NeXTBus.instructions(forMicroseconds: 4, speed: speed))
    #expect(try bus.readLong(at: sccPointers) == buffer + 2)
    #expect(try bus.readByte(at: sccCSR) == 0x08) // complete, no longer enabled
    #expect(try bus.readLong(at: 0x0200_7000) & sccDMAInterrupt != 0)
    #expect(bus.interruptLevel != 0)
    #expect(try bus.readByte(at: sccControlA) & 1 == 1) // RR0: character available
    #expect(try bus.readByte(at: sccDataA) == 0x41)
    try bus.writeByte(0x30, at: sccCSR) // the ROM's interrupt handler at $28DA
    #expect(try bus.readByte(at: sccCSR) == 0)
    #expect(try bus.readLong(at: 0x0200_7000) & sccDMAInterrupt == 0)
    #expect(bus.interruptLevel == 0)
}

/// Only that request is modeled: the others still stop the machine.
@Test func cube030OtherSCCRequestsStayUnsupported() throws {
    var bus = try NeXTBus(rom: cube030ROM(), model: .m68030)
    for (control, value): (UInt32, UInt8) in [(sccControlA, 0x80), (sccControlA, 0xE0), (sccControlA - 1, 0xC0)] {
        try bus.writeByte(1, at: control)
        #expect(throws: SCC.Unsupported.self) { try bus.writeByte(value, at: control) }
    }
}

/// The kernel sets GPO in the optical controller's status register with the floppy
/// controller's address at hand; MacXT has no optical controller, so nothing is selected.
@Test func cube030FloppySelectHasNothingToSelect() throws {
    var bus = try NeXTBus(rom: cube030ROM(), model: .m68030)
    try bus.writeByte(0x02, at: 0x0201_2004)
    #expect(try bus.readByte(at: 0x0201_2004) == 0)
}
