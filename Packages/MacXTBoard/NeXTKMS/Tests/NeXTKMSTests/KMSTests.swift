import Testing
import NeXTKMS

private struct TestDMA: SoundOutputDMA {
    var requests = 0
    mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int> {
        requests += 1
        return 0..<ram.count
    }
}

@Test func keyboardRecordAcknowledgesOnlyItsInterrupt() throws {
    var chip = KMS()
    var interrupts: UInt32 = 0x4000_0000
    try chip.writeByte(2, at: 2, interrupts: &interrupts)
    try chip.key(0x4A, down: true, interrupts: &interrupts)
    #expect(chip.recordPending)
    #expect(interrupts == 0x4000_0008)
    let record = (8..<12).reduce(UInt32(0)) { $0 << 8 | UInt32(chip.readByte(at: UInt32($1), interrupts: &interrupts)) }
    #expect(record == 0x1000_804A)
    #expect(!chip.recordPending)
    #expect(interrupts == 0x4000_0000)
}

@Test func soundRequestsRespectTimingAndUnderrun() throws {
    var chip = KMS()
    var dma = TestDMA()
    var interrupts: UInt32 = 0
    try chip.writeByte(2, at: 2, interrupts: &interrupts)
    try chip.writeByte(0x0F, at: 3, interrupts: &interrupts)
    try chip.writeData(0, interrupts: &interrupts)
    chip.soundOutMicrosecond(dma: &dma, ram: [0, 0, 0, 0], interrupts: &interrupts)
    #expect(dma.requests == 1)
    #expect(chip.soundOutQuietMicroseconds == 22)
    chip.passSoundOut(quietMicroseconds: 21)
    chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &interrupts)
    #expect(dma.requests == 2)
    #expect(interrupts == KMS.soundOverrunInterrupt)
    #expect(chip.soundOutQuietMicroseconds == 100)
    chip.reset()
    chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &interrupts)
    #expect(dma.requests == 2)
}
