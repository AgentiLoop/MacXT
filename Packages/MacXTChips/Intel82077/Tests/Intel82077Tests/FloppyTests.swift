import Foundation
import Testing
import EmulatorMedia
import Intel82077

private struct NoDMA: FloppyDMA {
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws {}
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {}
}
@Test func mediaLifecycle() throws {
    var chip = Floppy()
    #expect(!chip.hasMedia)
    #expect(throws: Floppy.ImageError.self) { try chip.insert(Media(data: Data([0]))) }
    try chip.insert(Media(data: Data(repeating: 0, count: 1_474_560)))
    var interrupts: UInt32 = 0
    #expect(chip.hasMedia)
    #expect(chip.read(8, interrupts: &interrupts) == 2)
    chip.reset(interrupts: &interrupts)
    #expect(chip.hasMedia)
    chip.eject()
    #expect(!chip.hasMedia)
}
@Test func scheduledResetInterrupt() throws {
    var chip = Floppy()
    var interrupts: UInt32 = 0
    try chip.write(4, to: 2, now: 0, interrupts: &interrupts)
    #expect(chip.deadline == 1_000_000)
    var dma = NoDMA()
    var ram: [UInt8] = []
    try chip.event(now: 1_000_000, dma: &dma, ram: &ram, interrupts: &interrupts)
    #expect(interrupts & Floppy.interrupt != 0)
    chip.reset(interrupts: &interrupts)
    #expect(interrupts & Floppy.interrupt == 0)
}
