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
    #expect(dma.readLong(channel: 0, register: .current(1)) == 0x0400_2000)
    #expect(dma.readLong(channel: 0, register: .initial) == 0x0400_1000)
}

@Test func dmaCSRCommandsSetAndResetState() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    try dma.writeLong(0x0003_0000, channel: 0, register: .csr, interrupts: &interrupts) // set enable, single update
    #expect(dma.readLong(channel: 0, register: .csr) == 0x0300_0000)
    try dma.writeLong(0x0010_0000, channel: 0, register: .csr, interrupts: &interrupts) // reset
    #expect(dma.readLong(channel: 0, register: .csr) == 0)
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
    #expect(!dma.transmitBusException)

    var bad = DMAController()
    try bad.writeLong(0x0300_0000, channel: 7, register: .current(0), interrupts: &interrupts)
    try bad.writeLong(0x0300_0004 | 0x8000_0000, channel: 7, register: .current(1), interrupts: &interrupts)
    try bad.writeLong(0x0001_0000, channel: 7, register: .csr, interrupts: &interrupts)
    buffer = []
    #expect(bad.ethernetTransmit(into: &buffer, ram: ram, interrupts: &interrupts) == false)
    #expect(bad.transmitBusException)
}
