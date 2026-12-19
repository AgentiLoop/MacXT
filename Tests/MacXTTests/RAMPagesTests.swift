import EmulatorMedia
import Foundation
import NeXTDMA
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// Main memory's change tracking for compiled code: CPU stores advance their page's counter,
// every other change (DMA, the `ram` property) advances the RAM epoch.

private func pagesROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

private func counts(_ bus: NeXTBus, _ pages: Range<Int>) -> [UInt32] { pages.map { bus.ramPages[$0] } }

@Test func cpuStoresAdvanceOnlyTheirPagesCounters() throws {
    var bus = try NeXTBus(rom: pagesROM())
    let epoch = bus.ramEpoch
    #expect(counts(bus, 0..<4) == [0, 0, 0, 0])

    try bus.writeByte(1, at: 0x0400_0010)
    #expect(counts(bus, 0..<4) == [2, 0, 0, 0])
    // A long across the boundary of pages 1 and 2 counts on both.
    try bus.writeLong(0x1122_3344, at: 0x0400_1FFE)
    #expect(counts(bus, 0..<4) == [2, 1, 1, 0])
    try bus.writeWord(0x5566, at: 0x0400_3000)
    #expect(counts(bus, 0..<4) == [2, 1, 1, 2])
    #expect(bus.ramEpoch == epoch)

    // Reads, ROM and video stores change nothing.
    _ = try bus.longRead(at: 0x0400_1FFE)
    _ = try bus.readByte(at: 0x0400_3000)
    try bus.writeLong(0xFFFF_FFFF, at: NeXTBus.videoBase)
    #expect(counts(bus, 0..<4) == [2, 1, 1, 2])
    #expect(bus.ramEpoch == epoch)
    #expect(try bus.longRead(at: 0x0400_1FFE) == 0x1122_3344)
}

@Test func changesFromOutsideTheCPUAdvanceTheEpoch() throws {
    var bus = try NeXTBus(rom: pagesROM())
    let epoch = bus.ramEpoch
    bus.ram[0x5000] = 7
    #expect(bus.ramEpoch == epoch &+ 1)
    bus.ram.withUnsafeMutableBytes { $0[0x5001] = 8 }
    #expect(bus.ramEpoch == epoch &+ 2)
    #expect(counts(bus, 5..<6) == [0])
    // Reading through the property does not.
    #expect(bus.ram[0x5000] == 7 && bus.ram[0x5001] == 8)
    #expect(bus.ramEpoch == epoch &+ 2)
}

@Test func dmaCountsEveryTransferThatWritesMemory() {
    var dma = DMAController()
    var ram = [UInt8](repeating: 0, count: 0x1000)
    var interrupts: UInt32 = 0
    // Channel 6 (DSP): next, limit, enable.
    try? dma.writeLong(0x0400_0010, channel: .dsp, register: .current(.next), interrupts: &interrupts)
    try? dma.writeLong(0x0400_0014, channel: .dsp, register: .current(.limit), interrupts: &interrupts)
    try? dma.writeLong(0x0001_0000, channel: .dsp, register: .csr, interrupts: &interrupts)
    _ = dma.dspByte(0xAB, toMemory: false, ram: &ram, interrupts: &interrupts)
    #expect(dma.memoryStores == 0)
    _ = dma.dspByte(0xAB, toMemory: true, ram: &ram, interrupts: &interrupts)
    #expect(dma.memoryStores == 1)
    #expect(ram[0x11] == 0xAB)
}

@Test func floppyDMAIntoMemoryAdvancesThePagesItReached() throws {
    var bus = try NeXTBus(rom: pagesROM(), model: .m68040, floppyDrive: true)
    var image = Data(repeating: 0x5A, count: 1_474_560)
    image[0] = 0xA5
    try bus.insertFloppy(Media(data: image))
    func send(_ bytes: [UInt8]) throws { for byte in bytes { try bus.writeByte(byte, at: 0x0201_4105) } }
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x40, at: 0x0201_4108)
    try bus.writeByte(0x14, at: 0x0201_4102)
    try send([0x13, 0, 0x58, 0])
    try send([0x03, 0xD1, 0x02])
    try bus.writeByte(0, at: 0x0201_4107)
    // READ DATA of sector 1 on cylinder 0 into $04002000.
    try bus.writeLong(0x0400_2000, at: 0x0200_4010)
    try bus.writeLong(0x0400_2200, at: 0x0200_4014)
    try bus.writeLong(0x0005_0000, at: 0x0200_0010)
    let epoch = bus.ramEpoch, before = counts(bus, 0..<8)
    try send([0x46, 0, 0, 0, 1, 2, 1, 0x1B, 0xFF])
    try bus.advance(instructions: NeXTBus.instructions(forMicroseconds: 300_000))
    #expect(bus.ram[0x2000] == 0xA5 && bus.ram[0x2001] == 0x5A)
    // The page it wrote ($2000) has a new counter, the others are as they were, and the
    // RAM epoch, which every compiled block would have to answer, is unchanged.
    let after = counts(bus, 0..<8)
    #expect(after[2] != before[2])
    #expect(after.enumerated().allSatisfy { $0.offset == 2 || $0.element == before[$0.offset] })
    #expect(bus.ramEpoch == epoch)
}
