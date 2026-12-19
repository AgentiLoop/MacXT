import Testing
import NeXTDMA

@Test func dmaDecodesCSRAndPointerRegisters() {
    #expect(DMAController.register(at: 0x0200_0010)?.channel == 0)          // SCSI CSR
    #expect(DMAController.register(at: 0x0200_4010)?.channel == 0)          // SCSI next
    #expect(DMAController.register(at: 0x0200_4000)?.channel == 0)          // SCSI saved next
    #expect(DMAController.register(at: 0x0200_4210)?.channel == 0)          // SCSI init buffer
    #expect(DMAController.register(at: 0x0200_5010)?.channel == 0)          // bit 12 ignored
    #expect(DMAController.register(at: 0x0200_0011) == nil)                 // not a long
    #expect(DMAController.register(at: 0x0202_0000) == nil)
}

@Test func dmaPointersReadBackAndInitBufferReadsNext() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    try dma.writeLong(0x0400_1000, channel: 0, register: .current(0), interrupts: &interrupts)
    try dma.writeLong(0x0400_2000, channel: 0, register: .current(1), interrupts: &interrupts)
    #expect(dma.longRead(channel: 0, register: .current(1)) == 0x0400_2000)
    #expect(dma.longRead(channel: 0, register: .initial) == 0x0400_1000)
}

@Test func dmaCSRCommandsSetAndResetState() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    try dma.writeLong(0x0003_0000, channel: 0, register: .csr, interrupts: &interrupts) // set enable, single update
    #expect(dma.longRead(channel: 0, register: .csr) == 0x0300_0000)
    try dma.writeLong(0x0010_0000, channel: 0, register: .csr, interrupts: &interrupts) // reset
    #expect(dma.longRead(channel: 0, register: .csr) == 0)
}

@Test func dmaMemoryToMemoryThrowsOnNonTurbo() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    for channel in [10, 11] {
        try dma.writeLong(0x0400_0000, channel: channel, register: .current(0), interrupts: &interrupts)
        try dma.writeLong(0x0400_0010, channel: channel, register: .current(1), interrupts: &interrupts)
    }
    try dma.writeLong(0x0001_0000, channel: 10, register: .csr, interrupts: &interrupts)
    #expect(throws: DMAController.Unsupported.memoryToMemory) {
        try dma.writeLong(0x0001_0000, channel: 11, register: .csr, interrupts: &interrupts)
    }
}

@Test func dmaEthernetTransmitReadsMainMemoryAndFaultsOutsideIt() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    let ram: [UInt8] = (0..<64).map { UInt8($0) }
    try dma.writeLong(DMAController.ramBase + 8, channel: 7, register: .current(0), interrupts: &interrupts)
    try dma.writeLong((DMAController.ramBase + 12) | 0x8000_0000, channel: 7, register: .current(1), interrupts: &interrupts)
    try dma.writeLong(0x0001_0000, channel: 7, register: .csr, interrupts: &interrupts)
    var buffer: [UInt8] = []
    #expect(dma.ethernetTransmit(into: &buffer, ram: ram, interrupts: &interrupts) == true)
    #expect(buffer == [8, 9, 10, 11])
    #expect(!dma.txFault)

    var bad = DMAController()
    try bad.writeLong(0x0300_0000, channel: 7, register: .current(0), interrupts: &interrupts)
    try bad.writeLong(0x0300_0004 | 0x8000_0000, channel: 7, register: .current(1), interrupts: &interrupts)
    try bad.writeLong(0x0001_0000, channel: 7, register: .csr, interrupts: &interrupts)
    buffer = []
    #expect(bad.ethernetTransmit(into: &buffer, ram: ram, interrupts: &interrupts) == false)
    #expect(bad.txFault)
}

/// The optical channel as the storage processor's block store uses it: whole bytes of main
/// memory, as many as the channel has left.
@Test func dmaOpticalChannelMovesBytesWhileEnabled() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    var ram: [UInt8] = (0..<64).map { UInt8($0) }
    #expect(dma.opticalBytes(16, ram: ram, interrupts: &interrupts).isEmpty)        // not enabled
    try dma.writeLong(DMAController.ramBase + 16, channel: 2, register: .current(0), interrupts: &interrupts)
    try dma.writeLong(DMAController.ramBase + 48, channel: 2, register: .current(1), interrupts: &interrupts)
    try dma.writeLong(0x0001_0000, channel: 2, register: .csr, interrupts: &interrupts)
    #expect(dma.opticalBytes(24, ram: ram, interrupts: &interrupts) == Array(16..<40))
    #expect(dma.longRead(channel: 2, register: .csr) == 0x0100_0000 && interrupts == 0)
    #expect(dma.opticalBytes(24, ram: ram, interrupts: &interrupts) == Array(40..<48)) // what is left
    #expect(dma.longRead(channel: 2, register: .csr) == 0x0800_0000 && interrupts == 0x0200_0000)
    #expect(dma.opticalBytes(8, ram: ram, interrupts: &interrupts).isEmpty)

    try dma.writeLong(0x0010_0000, channel: 2, register: .csr, interrupts: &interrupts)
    #expect(interrupts == 0)
    try dma.writeLong(DMAController.ramBase, channel: 2, register: .current(0), interrupts: &interrupts)
    try dma.writeLong(DMAController.ramBase + 4, channel: 2, register: .current(1), interrupts: &interrupts)
    try dma.writeLong(0x0005_0000, channel: 2, register: .csr, interrupts: &interrupts)
    let bytes: [UInt8] = [0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6]
    #expect(dma.opticalStore(bytes[...], ram: &ram, interrupts: &interrupts) == 4)
    #expect(Array(ram[0..<6]) == [0xA1, 0xA2, 0xA3, 0xA4, 4, 5])
    #expect(dma.takeStoredSpan() == 0..<4)
    #expect(dma.opticalStore(bytes[4...], ram: &ram, interrupts: &interrupts) == 0)

    // Outside main memory the channel faults and moves nothing.
    var bad = DMAController()
    interrupts = 0
    try bad.writeLong(0x0300_0000, channel: 2, register: .current(0), interrupts: &interrupts)
    try bad.writeLong(0x0300_0010, channel: 2, register: .current(1), interrupts: &interrupts)
    try bad.writeLong(0x0001_0000, channel: 2, register: .csr, interrupts: &interrupts)
    #expect(bad.opticalBytes(16, ram: ram, interrupts: &interrupts).isEmpty)
    #expect(bad.longRead(channel: 2, register: .csr) == 0x1800_0000 && interrupts == 0x0200_0000)
}
