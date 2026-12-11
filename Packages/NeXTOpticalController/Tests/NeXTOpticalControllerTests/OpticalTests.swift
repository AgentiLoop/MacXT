import Testing
import NeXTOpticalController

/// Memory side of the optical DMA channel: hands out `source` and collects what is written.
private struct FakeDMA: OpticalDMA {
    var source: [UInt8]
    var reads = 0
    var written: [UInt8] = []

    mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws {
        reads += 1
        while buffer.size < buffer.limit && !source.isEmpty {
            buffer.data[buffer.size] = source.removeFirst()
            buffer.size += 1
        }
    }

    mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8], interrupts: inout UInt32) throws {
        while buffer.size > 0 {
            written.append(buffer.data[buffer.limit - buffer.size])
            buffer.size -= 1
        }
    }
}

@Test func opticalDecodesRegistersEveryThirtyTwoBytes() {
    #expect(OpticalController.register(0x0201_2000) == 0)
    #expect(OpticalController.register(0x0201_2016) == 0x16)
    #expect(OpticalController.register(0x0201_2017) == nil)
    #expect(OpticalController.register(0x0201_2020) == 0)
    #expect(OpticalController.register(0x0201_4000) == nil)
}

@Test func opticalRegistersReadBackAndFloppySelectIsUnsupported() throws {
    var osp = OpticalController(), interrupts: UInt32 = 0
    try osp.writeByte(0x5A, register: 0, interrupts: &interrupts)
    try osp.writeByte(0xF3, register: 2, interrupts: &interrupts)
    #expect(osp.readByte(0) == 0x5A)
    #expect(osp.readByte(2) == 0x03) // the increment nibble is write-only
    try osp.writeByte(0x77, register: 0x0A, interrupts: &interrupts) // error status is read-only
    #expect(osp.readByte(0x0A) == 0)
    #expect(throws: OpticalController.Unsupported.floppySelect) {
        try osp.writeByte(0x02, register: 4, interrupts: &interrupts)
    }
    osp.reset(interrupts: &interrupts)
    #expect(osp.readByte(0) == 0)
}

@Test func opticalMemoryToBufferPassRaisesECCDone() throws {
    var osp = OpticalController(), interrupts: UInt32 = 0
    var dma = FakeDMA(source: (0..<OpticalController.dataSize).map { UInt8(truncatingIfNeeded: $0) })
    var ram: [UInt8] = []
    try osp.writeByte(0x08, register: 5, interrupts: &interrupts) // mask ECC done
    try osp.writeByte(0x40, register: 6, interrupts: &interrupts) // ECC disabled: memory passes
    try osp.writeByte(0x40, register: 7, interrupts: &interrupts) // start write
    #expect(osp.eccPending)
    var steps = 0
    while osp.eccPending && steps < 10 {
        try osp.eccStep(dma: &dma, ram: &ram, interrupts: &interrupts)
        steps += 1
    }
    #expect(!osp.eccPending)
    #expect(dma.reads == 1)
    #expect(osp.readByte(4) & 0x08 != 0)
    #expect(interrupts == OpticalController.interrupt)
}

@Test func opticalEncodeWaitsForADriveThatNeverComes() throws {
    var osp = OpticalController(), interrupts: UInt32 = 0
    var dma = FakeDMA(source: [UInt8](repeating: 0xA5, count: OpticalController.dataSize))
    var ram: [UInt8] = []
    try osp.writeByte(0x40, register: 7, interrupts: &interrupts) // start write with ECC on
    for _ in 0..<5 { try osp.eccStep(dma: &dma, ram: &ram, interrupts: &interrupts) }
    #expect(dma.reads == 1)
    #expect(dma.written.isEmpty)
    #expect(osp.eccPending) // still waiting for the disk write
    #expect(interrupts == 0)
}
