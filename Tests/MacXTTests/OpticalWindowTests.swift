import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func blankROM() -> Data {
    var rom = [UInt8](repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x102, with: [0x4E, 0x70])
    return Data(rom)
}

/// The optical storage processor's registers with no drive attached, as the ROMs and the
/// kernels use them: 23 bytes at $02012000, which the non-turbo ROM reaches at $02112000.
@Test(arguments: MachineType.allCases) func opticalRegistersAnswerOnEveryBoard(board: MachineType) throws {
    var bus = try NeXTBus(rom: blankROM(), machine: board)
    try bus.writeByte(0x88, at: 0x0201_2000)                // the turbo ROM's only write
    #expect(try bus.readByte(at: 0x0201_2000) == 0x88)
    try bus.writeByte(0xF2, at: 0x0211_2005)                // the kernel's, through the mirror
    #expect(try bus.readByte(at: 0x0201_2005) == 0xF2)
    try bus.writeByte(0x01, at: 0x0201_2004)
    try bus.writeByte(0xFC, at: 0x0201_2004)
    #expect(try bus.readByte(at: 0x0201_2004) == 0)        // no drive, nothing done
    #expect(throws: MachineError.unmapped(0x0201_2017, write: false)) { try bus.readByte(at: 0x0201_2017) }
    #expect(bus.interruptLevel == 0)
    bus.resetDevices()
    #expect(try bus.readByte(at: 0x0201_2000) == 0)
}

/// The power-on test of the NeXTcube's ROM (Rev 2.5 v66 at $0100381A), register write for
/// register write: NeXT's system test codes 81 to 86.
@Test func opticalBlockTestOfTheROMPasses() throws {
    var bus = try NeXTBus(rom: blankROM())
    let chip: UInt32 = 0x0211_2000, csr: UInt32 = 0x0200_0050, next: UInt32 = 0x0200_4050
    let plainAt: UInt32 = 0x0400_1000, checkedAt: UInt32 = 0x0400_2000, backAt: UInt32 = 0x0400_3000
    for index in 0..<1024 { try bus.writeByte(UInt8(truncatingIfNeeded: index), at: plainAt + UInt32(index)) }
    func done(_ bus: inout NeXTBus) throws -> Bool {
        for _ in 0..<8 {
            if try bus.readByte(at: chip + 4) & 0x08 != 0 { return true }
            try bus.tick()
        }
        return false
    }
    func channel(_ bus: inout NeXTBus, toMemory: Bool, from start: UInt32, bytes: UInt32, enable: Bool = true) throws {
        try bus.writeLong(toMemory ? 0x0034_0000 : 0x0030_0000, at: csr)
        try bus.writeLong(0, at: csr)
        try bus.writeLong(toMemory ? 0x0004_0000 : 0, at: csr)
        try bus.writeLong(start, at: next)
        try bus.writeLong(start + bytes, at: next + 4)
        if enable { try bus.writeLong(toMemory ? 0x0005_0000 : 0x0001_0000, at: csr) }
    }

    for (register, value) in zip(UInt32(16)...22, [0x35, 0, 0, 0x33, 0x44, 0x35, 0x33] as [UInt8]) {
        try bus.writeByte(value, at: chip + register)
    }
    try bus.writeByte(0x00, at: chip + 6)
    try bus.writeByte(0xFC, at: chip + 4)
    try bus.writeByte(0x00, at: chip + 5)
    try bus.writeByte(0x40, at: chip + 6)

    // 81: the command comes before the channel is enabled.
    try channel(&bus, toMemory: false, from: plainAt, bytes: 1024, enable: false)
    try bus.writeByte(0x40, at: chip + 7)
    for _ in 0..<8 { try bus.tick() }
    #expect(try bus.readByte(at: chip + 4) == 0)
    try bus.writeLong(0x0001_0000, at: csr)
    #expect(try done(&bus))
    #expect(try bus.longRead(at: next) == plainAt + 1024)
    #expect(try bus.longRead(at: csr) == 0x0800_0000)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0200_0000)   // the channel's interrupt, not the chip's

    // 82
    try channel(&bus, toMemory: true, from: checkedAt, bytes: 1296)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    try bus.writeByte(0xFC, at: chip + 4)
    try bus.writeByte(0x80, at: chip + 7)
    #expect(try bus.readByte(at: chip + 4) == 0)
    #expect(try done(&bus))
    #expect(try bus.longRead(at: next) == checkedAt + 1296)
    for row: UInt32 in 0..<32 {
        #expect(try bus.longRead(at: checkedAt + row * 36) == bus.longRead(at: plainAt + row * 32))
    }

    // The ROM's damage: eight single bytes and a run of 32.
    func change(_ bus: inout NeXTBus, _ offset: UInt32, _ body: (UInt8) -> UInt8) throws {
        try bus.writeByte(body(try bus.readByte(at: checkedAt + offset)), at: checkedAt + offset)
    }
    try change(&bus, 1) { ~$0 }
    try change(&bus, 50) { $0 &+ 1 }
    try change(&bus, 100) { ~$0 &- 100 }
    try change(&bus, 200) { $0 &- 1 }
    try change(&bus, 777) { ~$0 }
    try change(&bus, 890) { $0 &+ 23 }
    let neighbour = try bus.readByte(at: checkedAt + 1110)
    try change(&bus, 1111) { _ in neighbour &+ 39 }
    try change(&bus, 1290) { $0 &+ 22 }
    for offset: UInt32 in 533..<565 {
        try change(&bus, offset) { UInt8(truncatingIfNeeded: Int32(bitPattern: ~UInt32($0)) % 47 + 37) }
    }

    // 83, 84
    try channel(&bus, toMemory: false, from: checkedAt, bytes: 1296)
    try bus.writeByte(0xFC, at: chip + 4)
    try bus.writeByte(0x60, at: chip + 6)
    try bus.writeByte(0x40, at: chip + 7)
    #expect(try done(&bus))
    #expect(try bus.readByte(at: chip + 11) == 36)

    // 85, 86
    try channel(&bus, toMemory: true, from: backAt, bytes: 1024)
    try bus.writeByte(0xFC, at: chip + 4)
    try bus.writeByte(0x80, at: chip + 7)
    #expect(try done(&bus))
    for index: UInt32 in 0..<1024 { #expect(try bus.readByte(at: backAt + index) == UInt8(truncatingIfNeeded: index)) }
    try bus.writeLong(0x0030_0000, at: csr)
    try bus.writeLong(0x0034_0000, at: csr)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
}

private func startBlock(_ board: inout BoardRegisters) throws {
    _ = try board.writeDMALong(0x0400_0000, at: 0x0200_4050)
    _ = try board.writeDMALong(0x0400_0400, at: 0x0200_4054)
    try board.writeByte(0x40, at: 0x0201_2006)
    try board.writeByte(0x40, at: 0x0201_2007)
    _ = try board.writeDMALong(0x0031_0000, at: 0x0200_0050)
}

@Test func opticalBlockIsMovedAtTheNextInstructionAndResetForgetsIt() throws {
    var board = BoardRegisters()
    var ram = [UInt8](repeating: 0x5A, count: 4096)
    try startBlock(&board)
    #expect(board.opticalWaiting)
    board.opticalService(ram: &ram)
    #expect(!board.opticalWaiting)
    #expect(board.readDMALong(at: 0x0200_4050) == 0x0400_0400)
    #expect(try board.readByte(at: 0x0201_2004) == 0x08)
    #expect(board.pendingInterruptBits == 0x0200_0000)
    board.reset()
    #expect(!board.opticalWaiting)
    #expect(board.pendingInterruptBits == 0)
    #expect(try board.readByte(at: 0x0201_2004) == 0)
}

@Test func opticalBlockInABatchMatchesSingleTicks() throws {
    var single = BoardRegisters()
    try startBlock(&single)
    var batch = single
    var oneRAM = [UInt8](repeating: 0xA5, count: 4096)
    var batchRAM = oneRAM
    var oneTiming = BusTiming(baseCPUFrequencyMHz: 25)
    var batchTiming = oneTiming
    #expect(batchTiming.instructionsUntilNextDeviceDeadline(batch.outlook) == 0)
    for _ in 0..<256 { try oneTiming.advanceDevicesByOneInstruction(board: &single, ram: &oneRAM) }
    try batchTiming.advance(instructions: 256, board: &batch, ram: &batchRAM)
    #expect(!single.opticalWaiting && !batch.opticalWaiting)
    #expect(batch.pendingInterruptBits == single.pendingInterruptBits)
    #expect(batch.pendingInterruptBits & 0x0200_0000 != 0)
    #expect(try batch.readByte(at: 0x0201_2004) == 0x08)
    #expect(batch.microseconds == single.microseconds)
    #expect(batchRAM == oneRAM)
}
