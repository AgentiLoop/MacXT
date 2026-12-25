import Testing
import NeXTDMA

private typealias Channel = DMAController.Channel

/// Writes a register by its device address, as the guest does.
private func write(_ dma: inout DMAController, _ address: UInt32, _ value: UInt32, _ interrupts: inout UInt32) throws {
    let slot = try #require(DMAController.register(at: address))
    try dma.writeLong(value, channel: slot.channel, register: slot.register, interrupts: &interrupts)
}

private func read(_ dma: DMAController, _ address: UInt32) throws -> UInt32 {
    let slot = try #require(DMAController.register(at: address))
    return dma.longRead(channel: slot.channel, register: slot.register)
}

/// cpu.h's CSR addresses and struct dma_dev's layout behind each.
@Test func dmaRegistersLieWhereCpuHAndDmaDevPutThem() {
    let csrs: [(Channel, UInt32)] = [(.scsi, 0x0200_0010), (.soundOut, 0x0200_0040), (.disk, 0x0200_0050),
                                     (.soundIn, 0x0200_0080), (.printer, 0x0200_0090), (.scc, 0x0200_00C0),
                                     (.dsp, 0x0200_00D0), (.ethernetTransmit, 0x0200_0110),
                                     (.ethernetReceive, 0x0200_0150), (.video, 0x0200_0180),
                                     (.registerToMemory, 0x0200_01C0), (.memoryToRegister, 0x0200_01D0)]
    for (channel, address) in csrs {
        #expect(DMAController.register(at: address)! == (channel, .csr))
        #expect(DMAController.register(at: address + 0x4000)! == (channel, .current(.next)))
        #expect(DMAController.register(at: address + 0x400C)! == (channel, .current(.stop)))
        #expect(DMAController.register(at: address + 0x4200)! == (channel, .nextInitbuf))
    }
    #expect(DMAController.register(at: 0x0200_4000)! == (.scsi, .saved(.next)))
    #expect(DMAController.register(at: 0x0200_4104)! == (.ethernetTransmit, .saved(.limit)))
    #expect(DMAController.register(at: 0x0200_4144)! == (.ethernetReceive, .saved(.limit)))
    // The disk channel's saved copies would lie on the sound out channel's registers.
    #expect(DMAController.register(at: 0x0200_4040)! == (.soundOut, .current(.next)))
    #expect(DMAController.register(at: 0x0200_1010) == nil)
    #expect(DMAController.register(at: 0x0200_0012) == nil)
    #expect(DMAController.register(at: 0x0200_0020) == nil)
    for channel in Channel.allCases where channel != .video {
        #expect(channel.interrupt == 1 << UInt32(channel.rawValue))
    }
    #expect(Channel.scsi.interrupt == 0x0400_0000 && Channel.video.interrupt == 0x20)
}

/// nextdmareg.h's command bits; the next register that sets up the buffer reads back next.
@Test func dmaCSRCommandsDoWhatNextdmaregNames() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    try write(&dma, 0x0200_0010, 0x0007_0000, &interrupts)              // SETENABLE SETSUPDATE SETREAD
    #expect(try read(dma, 0x0200_0010) == 0x0700_0000)
    try write(&dma, 0x0200_0010, 0x0001_0000, &interrupts)              // SETWRITE is no bit
    #expect(try read(dma, 0x0200_0010) == 0x0300_0000)
    try write(&dma, 0x0200_0010, 0x0010_0000, &interrupts)              // RESET
    #expect(try read(dma, 0x0200_0010) == 0)
    try write(&dma, 0x0200_4210, 0x0400_1000, &interrupts)
    #expect(try read(dma, 0x0200_4010) == 0x0400_1000)
    #expect(try read(dma, 0x0200_4210) == 0x0400_1000)
}

/// "Clear complete conditional": on a stopped channel CLRCOMPLETE leaves COMPLETE, the state
/// NeXT's dma_intr looks for after it writes SETSUPDATE and CLRCOMPLETE; on a channel that went
/// on with start and stop it clears it.
@Test func dmaClearCompleteOnlyOnARunningChannel() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    var ram = [UInt8](repeating: 0, count: 64)
    try write(&dma, 0x0200_40D0, DMAController.ramBase, &interrupts)
    try write(&dma, 0x0200_40D4, DMAController.ramBase + 1, &interrupts)
    try write(&dma, 0x0200_00D0, 0x0001_0000, &interrupts)
    _ = dma.dspByte(7, toMemory: true, ram: &ram, interrupts: &interrupts)
    #expect(try read(dma, 0x0200_00D0) == 0x0800_0000 && interrupts == Channel.dsp.interrupt)
    try write(&dma, 0x0200_00D0, 0x000A_0000, &interrupts)
    #expect(try read(dma, 0x0200_00D0) == 0x0A00_0000 && interrupts == Channel.dsp.interrupt)

    try write(&dma, 0x0200_00D0, 0x0010_0000, &interrupts)
    #expect(interrupts == 0)
    try write(&dma, 0x0200_40D0, DMAController.ramBase, &interrupts)
    try write(&dma, 0x0200_40D4, DMAController.ramBase + 1, &interrupts)
    try write(&dma, 0x0200_40D8, DMAController.ramBase + 8, &interrupts)
    try write(&dma, 0x0200_40DC, DMAController.ramBase + 9, &interrupts)
    try write(&dma, 0x0200_00D0, 0x0003_0000, &interrupts)
    _ = dma.dspByte(1, toMemory: true, ram: &ram, interrupts: &interrupts)
    #expect(try read(dma, 0x0200_00D0) == 0x0900_0000)               // went on: dma_intr's $09000000
    #expect(try read(dma, 0x0200_40D0) == DMAController.ramBase + 8)
    try write(&dma, 0x0200_00D0, 0x0008_0000, &interrupts)
    #expect(try read(dma, 0x0200_00D0) == 0x0100_0000 && interrupts == 0)
}

/// A SCSI read as NeXT's kernel starts it (dma_start: RESET with the direction, next through
/// the register that sets up the buffer, limit, then SETENABLE), 40 bytes into a 48-byte
/// buffer, and the eight flushes of NeXT's SCSI driver on the older chip.
@Test func dmaSCSIReadInLinesAndTheOlderChipsFlush() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    var ram = [UInt8](repeating: 0xEE, count: 64)
    try write(&dma, 0x0200_0010, 0x0014_0000, &interrupts)
    try write(&dma, 0x0200_4210, DMAController.ramBase, &interrupts)
    try write(&dma, 0x0200_4014, DMAController.ramBase + 48, &interrupts)
    try write(&dma, 0x0200_0010, 0x0005_0000, &interrupts)
    var device = Array(UInt8(1)...UInt8(40))[...]
    let take = { () -> UInt8? in device.popFirst() }
    #expect(try dma.scsiReceive(nextByte: take, ram: &ram, interrupts: &interrupts))
    #expect(try read(dma, 0x0200_4010) == DMAController.ramBase + 16)
    #expect(try dma.scsiReceive(nextByte: take, ram: &ram, interrupts: &interrupts))
    #expect(try !dma.scsiReceive(nextByte: take, ram: &ram, interrupts: &interrupts))   // 8 held
    #expect(try read(dma, 0x0200_4010) == DMAController.ramBase + 32 && !dma.scsiIdle)
    for _ in 0..<8 { try dma.scsiFlush(ram: &ram, interrupts: &interrupts) }
    #expect(Array(ram[0..<40]) == Array(1...40))
    // Memory has what the device gave and no more, and the channel stands behind it, still running.
    #expect(Array(ram[40..<48]) == [UInt8](repeating: 0xEE, count: 8))
    #expect(try read(dma, 0x0200_4010) == DMAController.ramBase + 40 && read(dma, 0x0200_0010) == 0x0500_0000 && interrupts == 0)
    #expect(dma.takeStoredSpan() == 0..<40)
}

/// On the turbo boards one flush writes all the line holds.
@Test func dmaTurboFlushWritesWhatTheLineHolds() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    dma.turbo = true
    var ram = [UInt8](repeating: 0xEE, count: 64)
    try write(&dma, 0x0200_0010, 0x0094_0000, &interrupts)              // RESET INITBUF (turbo) SETREAD
    try write(&dma, 0x0200_4010, DMAController.ramBase, &interrupts)
    try write(&dma, 0x0200_4014, DMAController.ramBase + 32, &interrupts)
    try write(&dma, 0x0200_0010, 0x0005_0000, &interrupts)
    var device: ArraySlice<UInt8> = [9, 8, 7]
    #expect(try !dma.scsiReceive(nextByte: { device.popFirst() }, ram: &ram, interrupts: &interrupts))
    try dma.scsiFlush(ram: &ram, interrupts: &interrupts)
    #expect(Array(ram[0..<16]) == [9, 8, 7] + [UInt8](repeating: 0xEE, count: 13))
    #expect(try read(dma, 0x0200_4010) == DMAController.ramBase + 3)
    #expect(try read(dma, 0x0200_0010) == 0x0500_0000 && interrupts == 0)
}

/// A SCSI write with a second buffer: the channel reads a line, gives the chip what it takes,
/// and goes on with start and stop at the limit.
@Test func dmaSCSIWriteGoesOnWithStartAndStop() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    let ram: [UInt8] = (0..<64).map { UInt8($0) }
    try write(&dma, 0x0200_0010, 0x0010_0000, &interrupts)
    try write(&dma, 0x0200_4210, DMAController.ramBase + 4, &interrupts)
    try write(&dma, 0x0200_4014, DMAController.ramBase + 16, &interrupts)
    try write(&dma, 0x0200_4018, DMAController.ramBase + 32, &interrupts)
    try write(&dma, 0x0200_401C, DMAController.ramBase + 48, &interrupts)
    try write(&dma, 0x0200_0010, 0x0003_0000, &interrupts)
    var sent: [UInt8] = []
    var room = 5
    #expect(try dma.scsiSend(accept: { room -= 1; if room >= 0 { sent.append($0) }; return room >= 0 }, ram: ram, interrupts: &interrupts))
    #expect(sent == [4, 5, 6, 7, 8])
    #expect(try read(dma, 0x0200_0010) == 0x0900_0000 && interrupts == Channel.scsi.interrupt)
    #expect(try read(dma, 0x0200_4010) == DMAController.ramBase + 32)
    #expect(try !dma.scsiSend(accept: { sent.append($0); return true }, ram: ram, interrupts: &interrupts))
    #expect(sent == Array(4..<16))
    #expect(try dma.scsiSend(accept: { sent.append($0); return true }, ram: ram, interrupts: &interrupts))
    #expect(sent == Array(4..<16) + Array(32..<48))
    #expect(try read(dma, 0x0200_0010) == 0x0800_0000)
}

/// NeXT's drivers begin a buffer on a long and end it on a quad longword; one that does not is moved
/// all the same, to its last byte.
@Test func dmaSCSIBufferMayLieAnywhere() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    var ram = [UInt8](repeating: 0xEE, count: 64)
    try write(&dma, 0x0200_4010, DMAController.ramBase + 3, &interrupts)
    try write(&dma, 0x0200_4014, DMAController.ramBase + 21, &interrupts)
    try write(&dma, 0x0200_0010, 0x0005_0000, &interrupts)
    var device = Array(UInt8(1)...UInt8(30))[...]
    for _ in 0..<2 { #expect(try dma.scsiReceive(nextByte: { device.popFirst() }, ram: &ram, interrupts: &interrupts)) }
    #expect(Array(ram[0..<22]) == [0xEE, 0xEE, 0xEE] + Array(1...18) + [0xEE] && device.count == 12)
    #expect(try read(dma, 0x0200_0010) == 0x0C00_0000)
}

/// Sound out begins where next says and gives whole frames of four bytes.
@Test func dmaSoundOutBeginsAtNext() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    let ram = [UInt8](repeating: 0, count: 64)
    try write(&dma, 0x0200_4040, DMAController.ramBase + 2, &interrupts)
    try write(&dma, 0x0200_4044, DMAController.ramBase + 13, &interrupts)
    try write(&dma, 0x0200_0040, 0x0001_0000, &interrupts)
    #expect(dma.soundOut(atMost: 256, ram: ram, interrupts: &interrupts) == 2..<10)
    #expect(dma.soundOut(atMost: 256, ram: ram, interrupts: &interrupts).isEmpty)
    #expect(try read(dma, 0x0200_0040) == 0x0800_0000)
}

/// The floppy through the SCSI channel: whole lines while bytes come; a line not full waits.
@Test func dmaFloppyLineWaitsForItsBytes() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    var ram = [UInt8](repeating: 0xEE, count: 64)
    try write(&dma, 0x0200_4010, DMAController.ramBase, &interrupts)
    try write(&dma, 0x0200_4014, DMAController.ramBase + 32, &interrupts)
    try write(&dma, 0x0200_0010, 0x0005_0000, &interrupts)
    var device = Array(UInt8(1)...UInt8(20))[...]
    try dma.floppyToMemory(nextByte: { device.popFirst() }, ram: &ram, interrupts: &interrupts)
    #expect(Array(ram[0..<16]) == Array(1...16) && ram[16] == 0xEE)
    device = Array(UInt8(21)...UInt8(40))[...]
    try dma.floppyToMemory(nextByte: { device.popFirst() }, ram: &ram, interrupts: &interrupts)
    #expect(Array(ram[0..<32]) == Array(1...32) && device.count == 8)
    #expect(try read(dma, 0x0200_0010) == 0x0C00_0000 && interrupts == Channel.scsi.interrupt)
}

/// The transmit channel as NetBSD's driver sets it on the older chip: the limit with the
/// end-of-packet bit; outside main memory a bus exception.
@Test func dmaEthernetTransmitTakesTheBufferAndItsEndOfPacket() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    let ram: [UInt8] = (0..<64).map { UInt8($0) }
    try write(&dma, 0x0200_4310, DMAController.ramBase + 8, &interrupts)
    try write(&dma, 0x0200_4114, (DMAController.ramBase + 12) | 0x8000_0000, &interrupts)
    try write(&dma, 0x0200_0110, 0x0001_0000, &interrupts)
    var frame: [UInt8] = []
    #expect(dma.ethernetTransmit(into: &frame, ram: ram, interrupts: &interrupts) == true)
    #expect(frame == [8, 9, 10, 11] && !dma.txFault)
    #expect(try read(dma, 0x0200_0110) == 0x0800_0000 && interrupts == Channel.ethernetTransmit.interrupt)
    #expect(try read(dma, 0x0200_4114) == (DMAController.ramBase + 12) | 0x8000_0000)
    #expect(dma.ethernetTransmit(into: &frame, ram: ram, interrupts: &interrupts) == nil)

    var bad = DMAController()
    try write(&bad, 0x0200_4110, 0x0300_0000, &interrupts)
    try write(&bad, 0x0200_4114, 0x0300_0004 | 0x8000_0000, &interrupts)
    try write(&bad, 0x0200_0110, 0x0001_0000, &interrupts)
    #expect(bad.ethernetTransmit(into: &frame, ram: ram, interrupts: &interrupts) == false)
    #expect(bad.txFault)
    #expect(try read(bad, 0x0200_0110) == 0x1800_0000)
}

/// The converter fetches a block at a time; a buffer completes with its last bytes, and the channel
/// goes on into the one it is chained to.
@Test func dmaSoundOutGivesBlocksAndGoesOnIntoTheChainedBuffer() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    let ram = [UInt8](repeating: 0, count: 0x3000)
    try write(&dma, 0x0200_4040, DMAController.ramBase, &interrupts)
    try write(&dma, 0x0200_4044, DMAController.ramBase + 0x180, &interrupts)
    try write(&dma, 0x0200_4048, DMAController.ramBase + 0x2000, &interrupts)
    try write(&dma, 0x0200_404C, DMAController.ramBase + 0x2010, &interrupts)
    try write(&dma, 0x0200_0040, 0x0003_0000, &interrupts)
    #expect(dma.soundOut(atMost: 256, ram: ram, interrupts: &interrupts) == 0..<0x100)
    #expect(try read(dma, 0x0200_4040) == DMAController.ramBase + 0x100 && interrupts == 0)
    #expect(dma.soundOut(atMost: 256, ram: ram, interrupts: &interrupts) == 0x100..<0x180)
    #expect(try read(dma, 0x0200_0040) == 0x0900_0000 && interrupts == Channel.soundOut.interrupt)
    try write(&dma, 0x0200_0040, 0x0008_0000, &interrupts)
    #expect(dma.soundOut(atMost: 256, ram: ram, interrupts: &interrupts) == 0x2000..<0x2010)
    #expect(try read(dma, 0x0200_0040) == 0x0800_0000)
    #expect(dma.soundOut(atMost: 256, ram: ram, interrupts: &interrupts).isEmpty)
}

@Test func dmaMemoryToMemoryOnTheOlderChipHalts() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    try write(&dma, 0x0200_01C0, 0x0001_0000, &interrupts)
    #expect(throws: DMAController.Unsupported.memoryToMemory) {
        try write(&dma, 0x0200_01D0, 0x0001_0000, &interrupts)
    }
    var turbo = DMAController()
    turbo.turbo = true
    try write(&turbo, 0x0200_01C0, 0x0001_0000, &interrupts)
    try write(&turbo, 0x0200_01D0, 0x0001_0000, &interrupts)
}

/// The optical channel as the storage processor's block store uses it: whole bytes of main
/// memory, as many as the channel has left.
@Test func dmaOpticalChannelMovesBytesWhileEnabled() throws {
    var dma = DMAController(), interrupts: UInt32 = 0
    var ram: [UInt8] = (0..<64).map { UInt8($0) }
    #expect(dma.opticalBytes(16, ram: ram, interrupts: &interrupts).isEmpty)
    try write(&dma, 0x0200_4050, DMAController.ramBase + 16, &interrupts)
    try write(&dma, 0x0200_4054, DMAController.ramBase + 48, &interrupts)
    try write(&dma, 0x0200_0050, 0x0001_0000, &interrupts)
    #expect(dma.opticalBytes(24, ram: ram, interrupts: &interrupts) == Array(16..<40))
    #expect(try read(dma, 0x0200_0050) == 0x0100_0000 && interrupts == 0)
    #expect(dma.opticalBytes(24, ram: ram, interrupts: &interrupts) == Array(40..<48))
    #expect(try read(dma, 0x0200_0050) == 0x0800_0000 && interrupts == Channel.disk.interrupt)
    #expect(dma.opticalBytes(8, ram: ram, interrupts: &interrupts).isEmpty)

    try write(&dma, 0x0200_0050, 0x0010_0000, &interrupts)
    #expect(interrupts == 0)
    try write(&dma, 0x0200_4050, DMAController.ramBase, &interrupts)
    try write(&dma, 0x0200_4054, DMAController.ramBase + 4, &interrupts)
    try write(&dma, 0x0200_0050, 0x0005_0000, &interrupts)
    let bytes: [UInt8] = [0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6]
    #expect(dma.opticalStore(bytes[...], ram: &ram, interrupts: &interrupts) == 4)
    #expect(Array(ram[0..<6]) == [0xA1, 0xA2, 0xA3, 0xA4, 4, 5])
    #expect(dma.takeStoredSpan() == 0..<4)

    var bad = DMAController()
    interrupts = 0
    try write(&bad, 0x0200_4050, 0x0300_0000, &interrupts)
    try write(&bad, 0x0200_4054, 0x0300_0010, &interrupts)
    try write(&bad, 0x0200_0050, 0x0001_0000, &interrupts)
    #expect(bad.opticalBytes(16, ram: ram, interrupts: &interrupts).isEmpty)
    #expect(try read(bad, 0x0200_0050) == 0x1800_0000 && interrupts == Channel.disk.interrupt)
}
