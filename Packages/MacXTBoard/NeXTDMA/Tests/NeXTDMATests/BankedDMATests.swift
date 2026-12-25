import Testing
import NeXTDMA
import NeXTKMS
import EmulatorAudio

private func arm(_ dma: inout DMAController, _ channel: DMAController.Channel,
                 offset: Int, count: Int, receive: Bool = false, interrupts: inout UInt32) throws {
    try dma.writeLong(0x0010_0000, channel: channel, register: .csr, interrupts: &interrupts)
    try dma.writeLong(DMAController.ramBase + UInt32(offset), channel: channel,
                      register: .nextInitbuf, interrupts: &interrupts)
    try dma.writeLong(DMAController.ramBase + UInt32(offset + count), channel: channel,
                      register: .current(.limit), interrupts: &interrupts)
    try dma.writeLong(receive ? 0x0005_0000 : 0x0001_0000, channel: channel,
                      register: .csr, interrupts: &interrupts)
}

@Suite(.serialized) struct BankedDMATests {
    @Test func byteChannelsUseCanonicalOffsetsAndIgnoreEmptyStores() throws {
        for (color, turbo, size) in [(false, false, 1), (true, false, 2), (false, true, 2), (true, true, 2)] {
            let banks = try RAMBanks(megabytes: [size, 0, size, 0], color: color, turbo: turbo)
            var dma = DMAController(), interrupts: UInt32 = 0
            dma.ramBanks = banks
            var ram = [UInt8](repeating: 0xEE, count: banks.addressBytes)
            let mirror = size << 20
            let offset = banks.windowBytes * 2 + mirror + 7
            try arm(&dma, .dsp, offset: offset, count: 1, interrupts: &interrupts)
            let result = dma.dspByte(0xA5, toMemory: true, ram: &ram, interrupts: &interrupts)
            let canonical = banks.windowBytes * 2 + 7
            #expect(result.blockEnd && interrupts == DMAController.Channel.dsp.interrupt)
            #expect(ram[canonical] == 0xA5 && ram[offset] == 0xEE)
            #expect(dma.takeStoredSpan() == canonical..<(canonical + 1))
            #expect(dma.takeStoredSpan() == nil)
            try arm(&dma, .scc, offset: offset, count: 1, interrupts: &interrupts)
            #expect(dma.sccTransmitByte(ram: ram, interrupts: &interrupts) == 0xA5)
            try arm(&dma, .dsp, offset: offset, count: 1, interrupts: &interrupts)
            #expect(dma.dspByte(0, toMemory: false, ram: &ram, interrupts: &interrupts).byte == 0xA5)

            let empty = banks.windowBytes + 0x1234
            let stores = dma.memoryStores
            try arm(&dma, .dsp, offset: empty, count: 4, interrupts: &interrupts)
            for _ in 0..<4 { _ = dma.dspByte(0xFF, toMemory: true, ram: &ram, interrupts: &interrupts) }
            #expect(dma.memoryStores == stores && dma.takeStoredSpan() == nil)
            #expect(Array(ram[empty..<(empty + 4)]) == [0xEE, 0xEE, 0xEE, 0xEE])
            try arm(&dma, .scc, offset: empty, count: 4, interrupts: &interrupts)
            let address = DMAController.ramBase + UInt32(empty)
            let expected = [UInt8(address >> 24), UInt8(truncatingIfNeeded: address >> 16), 0x12, 0x34]
            let actual = (0..<4).map { _ in dma.sccTransmitByte(ram: ram, interrupts: &interrupts)! }
            #expect(actual == expected)
        }
    }

    @Test func opticalTransfersCrossMirrorsAndEmptyBankBoundaries() throws {
        let banks = try RAMBanks(megabytes: [1, 0, 1, 0], color: false, turbo: false)
        var dma = DMAController(), interrupts: UInt32 = 0
        dma.ramBanks = banks
        var ram = [UInt8](repeating: 0xEE, count: banks.addressBytes)
        let size = 1 << 20
        let bytes: [UInt8] = [1, 2, 3, 4, 5, 6, 7, 8]
        try arm(&dma, .disk, offset: size - 4, count: 8, receive: true, interrupts: &interrupts)
        #expect(dma.opticalStore(bytes[...], ram: &ram, interrupts: &interrupts) == 8)
        #expect(Array(ram[(size - 4)..<size]) == [1, 2, 3, 4])
        #expect(Array(ram[0..<4]) == [5, 6, 7, 8])
        #expect(dma.takeStoredSpan() == 0..<size)
        #expect(interrupts == DMAController.Channel.disk.interrupt)
        try arm(&dma, .disk, offset: size - 4, count: 8, interrupts: &interrupts)
        #expect(dma.opticalBytes(8, ram: ram, interrupts: &interrupts) == bytes)

        let boundary = banks.windowBytes
        try arm(&dma, .disk, offset: boundary - 4, count: 8, receive: true, interrupts: &interrupts)
        #expect(dma.opticalStore(bytes[...], ram: &ram, interrupts: &interrupts) == 8)
        #expect(dma.takeStoredSpan() == (size - 4)..<size)
        #expect(Array(ram[boundary..<(boundary + 4)]) == [0xEE, 0xEE, 0xEE, 0xEE])
        try arm(&dma, .disk, offset: boundary - 4, count: 8, interrupts: &interrupts)
        #expect(dma.opticalBytes(8, ram: ram, interrupts: &interrupts) == [1, 2, 3, 4, 5, 0, 0, 0])
        try arm(&dma, .disk, offset: boundary * 2 - 4, count: 8, receive: true, interrupts: &interrupts)
        #expect(dma.opticalStore(bytes[...], ram: &ram, interrupts: &interrupts) == 8)
        #expect(dma.takeStoredSpan() == (boundary * 2)..<(boundary * 2 + 4))
        #expect(Array(ram[(boundary * 2)..<(boundary * 2 + 4)]) == [5, 6, 7, 8])
    }

    @Test func scsiAndFloppyShareMappedLinesIncludingFlush() throws {
        let banks = try RAMBanks(megabytes: [1, 0, 0, 0], color: false, turbo: false)
        let mirror = 1 << 20
        for floppy in [false, true] {
            var dma = DMAController(), interrupts: UInt32 = 0
            dma.ramBanks = banks
            var ram = [UInt8](repeating: 0xEE, count: banks.addressBytes)
            let bytes = Array(UInt8(1)...UInt8(16))
            var device = bytes[...]
            try arm(&dma, .scsi, offset: mirror, count: 16, receive: true, interrupts: &interrupts)
            if floppy {
                try dma.floppyToMemory(nextByte: { device.popFirst() }, ram: &ram, interrupts: &interrupts)
            } else {
                #expect(try dma.scsiReceive(nextByte: { device.popFirst() }, ram: &ram, interrupts: &interrupts))
            }
            #expect(Array(ram[0..<16]) == bytes && ram[mirror] == 0xEE)
            #expect(dma.takeStoredSpan() == 0..<16)
            var sent: [UInt8] = []
            try arm(&dma, .scsi, offset: mirror, count: 16, interrupts: &interrupts)
            if floppy {
                try dma.floppyFromMemory(accept: { sent.append($0); return true }, ram: ram, interrupts: &interrupts)
            } else {
                #expect(try dma.scsiSend(accept: { sent.append($0); return true }, ram: ram, interrupts: &interrupts))
            }
            #expect(sent == bytes)
            try arm(&dma, .scsi, offset: mirror + 16, count: 16, receive: true, interrupts: &interrupts)
            device = [9, 8, 7]
            #expect(try !dma.scsiReceive(nextByte: { device.popFirst() }, ram: &ram, interrupts: &interrupts))
            try dma.scsiFlush(ram: &ram, interrupts: &interrupts)
            #expect(Array(ram[16..<20]) == [9, 8, 7, 0xEE])
            #expect(dma.takeStoredSpan() == 16..<19)
        }
    }

    @Test func ethernetCrossesAMirrorAndDiscardsEmptyReceives() throws {
        let banks = try RAMBanks(megabytes: [1, 0, 0, 0], color: false, turbo: false)
        var dma = DMAController(), interrupts: UInt32 = 0
        dma.ramBanks = banks
        var ram = [UInt8](repeating: 0xEE, count: banks.addressBytes)
        let mirror = 1 << 20, bytes = Array(UInt8(0)..<UInt8(32))
        var position = 0
        try arm(&dma, .ethernetReceive, offset: mirror - 16, count: 32, receive: true, interrupts: &interrupts)
        try dma.ethernetReceive(bytes, position: &position, ram: &ram, interrupts: &interrupts)
        #expect(position == 32 && dma.takeStoredSpan() == 0..<mirror)
        #expect(dma.rxLimit == DMAController.ramBase + UInt32(mirror + 16))
        var sent: [UInt8] = []
        try arm(&dma, .ethernetTransmit, offset: mirror - 16, count: 32, interrupts: &interrupts)
        try dma.writeLong((DMAController.ramBase + UInt32(mirror + 16)) | 0x8000_0000,
                          channel: .ethernetTransmit, register: .current(.limit), interrupts: &interrupts)
        #expect(dma.ethernetTransmit(into: &sent, ram: ram, interrupts: &interrupts) == true)
        #expect(sent == bytes && !dma.txFault)
        let stores = dma.memoryStores
        position = 0
        try arm(&dma, .ethernetReceive, offset: banks.windowBytes, count: 32, receive: true, interrupts: &interrupts)
        try dma.ethernetReceive(bytes, position: &position, ram: &ram, interrupts: &interrupts)
        #expect(position == 32 && dma.memoryStores == stores && dma.takeStoredSpan() == nil)
    }

    @Test func soundPlaybackResolvesMirrors() throws {
        let banks = try RAMBanks(megabytes: [1, 0, 0, 0], color: false, turbo: false)
        var dma = DMAController(), interrupts: UInt32 = 0, kms = KMS()
        dma.ramBanks = banks
        var ram = [UInt8](repeating: 0xEE, count: banks.addressBytes)
        let mirror = 1 << 20
        ram.replaceSubrange((mirror - 4)..<mirror, with: [0, 1, 0, 2])
        ram.replaceSubrange(0..<4, with: [0, 3, 0, 4])
        let sink = SoundBuffer()
        kms.sink = sink
        try kms.writeByte(2, at: 2, interrupts: &interrupts)
        try kms.writeByte(0x0F, at: 3, interrupts: &interrupts)
        try kms.writeData(0, interrupts: &interrupts)
        try arm(&dma, .soundOut, offset: mirror - 4, count: 8, interrupts: &interrupts)
        kms.soundOutMicrosecond(dma: &dma, ram: ram, interrupts: &interrupts)
        #expect(sink.take(frames: 2) == [1, 2, 3, 4])
        // The buffer's last bytes are fetched, so it is done.
        #expect(interrupts == DMAController.Channel.soundOut.interrupt && kms.soundOutQuietMicroseconds == 45)
        #expect(dma.soundOut(atMost: 256, ram: ram, interrupts: &interrupts).isEmpty)
        #expect(interrupts == DMAController.Channel.soundOut.interrupt)
    }

    @Test func decodedWindowAndBackingArrayBoundsRaiseBusExceptions() throws {
        let banks = try RAMBanks(megabytes: [2, 0, 0, 0], color: true, turbo: false)
        for (capacity, offset) in [(banks.addressBytes + 16, banks.addressBytes), (32, 32)] {
            var dma = DMAController(), interrupts: UInt32 = 0
            dma.ramBanks = banks
            var ram = [UInt8](repeating: 0xEE, count: capacity)
            try arm(&dma, .dsp, offset: offset, count: 1, interrupts: &interrupts)
            #expect(!dma.dspByte(1, toMemory: true, ram: &ram, interrupts: &interrupts).blockEnd)
            #expect(dma.longRead(channel: .dsp, register: .csr) == 0x1800_0000)
            #expect(interrupts == DMAController.Channel.dsp.interrupt && dma.memoryStores == 0)
        }
    }
}
