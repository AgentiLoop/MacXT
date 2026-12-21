import Testing
import NeXTDMA

// Recovery scenarios adapted from MacXT2's DMABusErrorTests, using MacXT's
// line-buffered SCSI interface and RAM-only DMA address window.
@Suite struct SCSIFaultRecoveryTests {
    @Test(arguments: [false, true], [false, true])
    func resetAndRearm(turbo: Bool, toMemory: Bool) throws {
        for prefixCount in [0, 16] {
            var dma = DMAController(), interrupts: UInt32 = 0
            dma.turbo = turbo
            var ram = [UInt8](repeating: 0xA5, count: 256)
            let fault = DMAController.ramBase + UInt32(ram.count)
            let start = fault - UInt32(prefixCount)
            let recovery = DMAController.ramBase + 32
            let payload = Array(UInt8(1)...UInt8(32))
            let direction: UInt32 = toMemory ? 0x0004_0000 : 0
            let directionState: UInt32 = toMemory ? 0x0400_0000 : 0
            if !toMemory {
                ram.replaceSubrange((ram.count - prefixCount)..<ram.count, with: payload.prefix(prefixCount))
            }
            try dma.writeLong(start, channel: .scsi, register: .nextInitbuf, interrupts: &interrupts)
            try dma.writeLong(start + 32, channel: .scsi, register: .current(.limit), interrupts: &interrupts)
            try dma.writeLong(recovery, channel: .scsi, register: .current(.start), interrupts: &interrupts)
            try dma.writeLong(recovery + 32, channel: .scsi, register: .current(.stop), interrupts: &interrupts)
            try dma.writeLong(direction | 0x0003_0000, channel: .scsi, register: .csr, interrupts: &interrupts)
            var device = payload[...], sent: [UInt8] = []
            for line in 0...prefixCount / 16 {
                let moved: Bool
                if toMemory {
                    moved = try dma.scsiReceive(nextByte: { device.popFirst() }, ram: &ram, interrupts: &interrupts)
                } else {
                    moved = try dma.scsiSend(accept: { sent.append($0); return true }, ram: ram, interrupts: &interrupts)
                }
                #expect(moved == (line < prefixCount / 16))
            }
            #expect(dma.longRead(channel: .scsi, register: .csr) == directionState | 0x1A00_0000)
            #expect(dma.longRead(channel: .scsi, register: .current(.next)) == fault)
            #expect(dma.longRead(channel: .scsi, register: .current(.start)) == recovery)
            #expect(dma.longRead(channel: .scsi, register: .current(.stop)) == recovery + 32)
            #expect(interrupts == DMAController.Channel.scsi.interrupt)
            #expect(Array(ram.suffix(prefixCount)) == Array(payload.prefix(prefixCount)))
            if !toMemory { #expect(sent == Array(payload.prefix(prefixCount))) }

            let remaining = device, stores = dma.memoryStores, sentBefore = sent
            for _ in 0..<2 {
                #expect(try !dma.scsiReceive(nextByte: { device.popFirst() }, ram: &ram, interrupts: &interrupts))
                #expect(try !dma.scsiSend(accept: { sent.append($0); return true }, ram: ram, interrupts: &interrupts))
                try dma.scsiFlush(ram: &ram, interrupts: &interrupts)
            }
            #expect(device == remaining && sent == sentBefore && dma.memoryStores == stores)
            #expect(dma.longRead(channel: .scsi, register: .current(.next)) == fault)
            #expect(Array(ram[32..<64]) == [UInt8](repeating: 0xA5, count: 32))

            try dma.writeLong(direction | 0x0010_0000, channel: .scsi, register: .csr, interrupts: &interrupts)
            #expect(dma.longRead(channel: .scsi, register: .csr) == directionState)
            #expect(interrupts == 0)
            // INITBUF through nextInitbuf discards the failed receive's staged line.
            let recovered = Array(UInt8(65)...UInt8(96))
            if !toMemory { ram.replaceSubrange(32..<64, with: recovered) }
            device = recovered[...]
            sent = []
            try dma.writeLong(recovery, channel: .scsi, register: .nextInitbuf, interrupts: &interrupts)
            try dma.writeLong(recovery + 32, channel: .scsi, register: .current(.limit), interrupts: &interrupts)
            try dma.writeLong(direction | 0x0001_0000, channel: .scsi, register: .csr, interrupts: &interrupts)
            for _ in 0..<2 {
                if toMemory {
                    #expect(try dma.scsiReceive(nextByte: { device.popFirst() }, ram: &ram, interrupts: &interrupts))
                } else {
                    #expect(try dma.scsiSend(accept: { sent.append($0); return true }, ram: ram, interrupts: &interrupts))
                }
            }
            #expect(Array(ram[32..<64]) == recovered)
            #expect(ram[31] == 0xA5 && ram[64] == 0xA5)
            if toMemory { #expect(device.isEmpty) } else { #expect(sent == recovered) }
            #expect(dma.longRead(channel: .scsi, register: .current(.next)) == recovery + 32)
            #expect(dma.longRead(channel: .scsi, register: .csr) == directionState | 0x0800_0000)
            #expect(interrupts == DMAController.Channel.scsi.interrupt)
        }
    }
}
