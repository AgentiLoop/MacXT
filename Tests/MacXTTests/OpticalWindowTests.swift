import Foundation
import Testing
@testable import MacXTCore

private func blankROM() -> Data {
    var rom = [UInt8](repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x102, with: [0x4E, 0x70])
    return Data(rom)
}

/// The cube retains its ECC controller even though no magneto-optical drive is attached.
@Test func opticalControllerRegistersMirrorWithoutADrive() throws {
    var bus = try NeXTBus(rom: blankROM())
    for base: UInt32 in [0x0201_2000, 0x0201_2020, 0x0201_3FE0] {
        try bus.writeByte(0xA5, at: base)
        try bus.writeByte(0xBC, at: base + 2)
        #expect(try bus.readByte(at: 0x0201_2000) == 0xA5)
        #expect(try bus.readByte(at: base + 2) == 0x0C)
        try bus.writeByte(0x20, at: base + 7)
        #expect(try bus.readByte(at: base + 8) == 0)
        #expect(try bus.readByte(at: base + 9) == 0)
    }
    #expect(bus.interruptLevel == 0)
    bus.resetDevices()
    #expect(try bus.readByte(at: 0x0201_2000) == 0)
}

private func startECCTransfer(_ board: inout BoardRegisters) throws {
    _ = try board.writeDMALong(0x0400_0000, at: 0x0200_4050)
    _ = try board.writeDMALong(0x0400_0400, at: 0x0200_4054)
    _ = try board.writeDMALong(0x0031_0000, at: 0x0200_0050)
    try board.writeByte(0x08, at: 0x0201_2005)
    try board.writeByte(0x48, at: 0x0201_2006)
    try board.writeByte(0x40, at: 0x0201_2007)
}

@Test func opticalECCTransferRaisesCompletionAndResetClearsIt() throws {
    var board = BoardRegisters(model: .m68040)
    var ram = [UInt8](repeating: 0x5A, count: 4096)
    try startECCTransfer(&board)
    #expect(board.opticalECCPending)
    #expect(try board.opticalECCStep(ram: &ram))
    #expect(board.readDMALong(at: 0x0200_4050) == 0x0400_0400)
    #expect(try board.opticalECCStep(ram: &ram))
    #expect(!board.opticalECCPending)
    #expect(try board.readByte(at: 0x0201_2004) == 0x08)
    #expect(board.interruptStatus & 0x0200_2000 == 0x0200_2000)
    board.reset()
    #expect(!board.opticalECCPending)
    #expect(board.interruptStatus == 0)
}

@Test func opticalECCBatchedTimingMatchesSingleTicks() throws {
    var single = BoardRegisters(model: .m68040)
    try startECCTransfer(&single)
    var batch = single
    var oneRAM = [UInt8](repeating: 0xA5, count: 4096)
    var batchRAM = oneRAM
    var oneTiming = BusTiming(speed: .normal, baseCPUFrequencyMHz: 25)
    var batchTiming = oneTiming
    #expect(batchTiming.quietInstructions(batch.outlook) == 0)
    for _ in 0..<256 { try oneTiming.tick(board: &single, ram: &oneRAM) }
    try batchTiming.advance(instructions: 256, board: &batch, ram: &batchRAM)
    #expect(!single.opticalECCPending && !batch.opticalECCPending)
    #expect(batch.interruptStatus == single.interruptStatus)
    #expect(batch.interruptStatus & 0x2000 != 0)
    #expect(batch.microseconds == single.microseconds)
    #expect(batchRAM == oneRAM)
}
