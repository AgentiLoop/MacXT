/// Fujitsu MB610313 DMA controller register storage: one CSR per channel at
/// $02000000 + base and the next/limit/start/stop (plus saved and init) pointers at
/// $02004000 + base. Reference: Previous src/dma.c 33–360 and src/ioMemTabNEXT.c 37–152
/// (itomato mirror HEAD 3c34677); emulator evidence, not NeXT hardware documentation.
/// The decode mask $1EFFF ignores address bit 12. Registers are 32-bit only ("writes MUST
/// be 32-bit"); narrower accesses stay unmapped host diagnostics. Only the Ethernet
/// channels transfer (dma.c 796–900), to and from main memory. Memory-to-memory
/// transfers throw.
struct DMAController {
    enum Unsupported: Error, CustomStringConvertible {
        case memoryToMemory, unalignedEthernetReceive
        var description: String {
            self == .memoryToMemory ? "Unimplemented DMA memory-to-memory transfer"
                : "Unimplemented unaligned Ethernet receive DMA buffer"
        }
    }

    enum Register { case csr, saved(Int), current(Int), initial }

    // base, has saved pointers, has init register, interrupt status bit (sysReg.h).
    private static let layout: [(base: UInt32, saved: Bool, initial: Bool, interrupt: UInt32)] = [
        (0x010, true, true, 0x0400_0000),   // SCSI
        (0x040, true, true, 0x0080_0000),   // sound out
        (0x050, false, true, 0x0200_0000),  // optical disk
        (0x080, true, true, 0x0040_0000),   // sound in
        (0x090, false, true, 0x0100_0000),  // printer
        (0x0C0, false, false, 0x0020_0000), // SCC
        (0x0D0, false, true, 0x0010_0000),  // DSP
        (0x110, true, true, 0x1000_0000),   // Ethernet transmit
        (0x150, true, true, 0x0800_0000),   // Ethernet receive
        (0x180, false, false, 0x0000_0020), // video
        (0x1C0, false, true, 0x0004_0000),  // R2M
        (0x1D0, false, true, 0x0008_0000),  // M2R
    ]
    private static let r2m = 10, m2r = 11

    private struct Channel {
        var csr: UInt32 = 0
        var saved = [UInt32](repeating: 0, count: 4) // next, limit, start, stop
        var current = [UInt32](repeating: 0, count: 4)
    }
    private var channels = [Channel](repeating: Channel(), count: 12)

    /// The channel and register at a device-bank address ($02000000–$0201FFFF), if any.
    static func register(at address: UInt32) -> (channel: Int, register: Register)? {
        guard (0x0200_0000..<0x0202_0000).contains(address), address & 3 == 0 else { return nil }
        let offset = (address - 0x0200_0000) & 0x1_EFFF
        for (index, channel) in layout.enumerated() {
            if offset == channel.base { return (index, .csr) }
            let current = 0x4000 + channel.base
            if (current..<current + 16).contains(offset) { return (index, .current(Int(offset - current) / 4)) }
            if channel.saved, (current - 16..<current).contains(offset) {
                return (index, .saved(Int(offset + 16 - current) / 4))
            }
            if channel.initial, offset == 0x4200 + channel.base { return (index, .initial) }
        }
        return nil
    }

    func readLong(channel: Int, register: Register) -> UInt32 {
        switch register {
        case .csr: channels[channel].csr
        case .saved(let index): channels[channel].saved[index]
        case .current(let index): channels[channel].current[index]
        case .initial: channels[channel].current[0] // DMA_Init_Read returns next.
        }
    }

    mutating func writeLong(_ value: UInt32, channel: Int, register: Register, interrupts: inout UInt32) throws {
        switch register {
        case .saved(let index): channels[channel].saved[index] = value
        case .current(let index): channels[channel].current[index] = value
        case .initial: channels[channel].current[0] = value // No DMA buffers are modeled.
        case .csr: try writeCSR(value, channel: channel, interrupts: &interrupts)
        }
    }

    private static let ethernetTransmit = 7, ethernetReceive = 8
    private static let enable: UInt32 = 0x0100_0000, singleUpdate: UInt32 = 0x0200_0000
    private static let complete: UInt32 = 0x0800_0000, busException: UInt32 = 0x1000_0000
    // Ethernet pointer flags, dma.c 796–798: end and beginning of packet.
    private static let endOfPacket: UInt32 = 0x8000_0000, beginningOfPacket: UInt32 = 0x4000_0000

    /// The RAM index of a DMA address, or nil where Previous's get_byte/put_byte would
    /// bus-error. Only main memory is a DMA target here.
    private static func ramIndex(_ address: UInt32, ram: [UInt8]) -> Int? {
        let index = Int(address) - Int(NeXTBus.ramBase)
        return ram.indices.contains(index) ? index : nil
    }

    /// dma_enet_interrupt: COMPLETE, then chain to start/stop or disable.
    private mutating func ethernetInterrupt(_ channel: Int, interrupts: inout UInt32) {
        channels[channel].csr |= Self.complete
        if channels[channel].csr & Self.singleUpdate != 0 {
            channels[channel].current[0] = channels[channel].current[2]
            channels[channel].current[1] = channels[channel].current[3]
            channels[channel].csr &= ~Self.singleUpdate
        } else {
            channels[channel].csr &= ~Self.enable
        }
        interrupts |= Self.layout[channel].interrupt
    }

    /// dma_enet_read_memory: appends next..limit (without its flag bits) to `buffer`,
    /// up to 64 KiB. Nil when the channel is disabled; true when the limit carried EOP.
    mutating func ethernetTransmit(into buffer: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool? {
        let channel = Self.ethernetTransmit
        guard channels[channel].csr & Self.enable != 0 else { return nil }
        if buffer.isEmpty { channels[channel].saved[0] = channels[channel].current[0] }
        let limit = channels[channel].current[1] & ~(Self.endOfPacket | Self.beginningOfPacket)
        while channels[channel].current[0] < limit && buffer.count < 0x1_0000 {
            guard let index = Self.ramIndex(channels[channel].current[0], ram: ram) else {
                channels[channel].csr = (channels[channel].csr & ~Self.enable) | Self.complete | Self.busException
                break
            }
            buffer.append(ram[index])
            channels[channel].current[0] += 1
        }
        let packetDone = channels[channel].current[1] & Self.endOfPacket != 0
        ethernetInterrupt(channel, interrupts: &interrupts)
        return packetDone
    }

    /// dma_enet_write_memory: stores `packet[position...]` from next up to limit and
    /// advances `position`. Returns without effect when the channel is disabled.
    mutating func ethernetReceive(_ packet: [UInt8], position: inout Int, endOfChain: Bool,
                                  ram: inout [UInt8], interrupts: inout UInt32) throws {
        let channel = Self.ethernetReceive
        guard channels[channel].csr & Self.enable != 0 else { return }
        if channels[channel].current[0] % 16 != 0 || channels[channel].current[1] % 16 != 0 {
            throw Unsupported.unalignedEthernetReceive // Previous aborts here.
        }
        if position == 0 { channels[channel].saved[0] = channels[channel].current[0] }
        while channels[channel].current[0] < channels[channel].current[1] && position < packet.count {
            guard let index = Self.ramIndex(channels[channel].current[0], ram: ram) else {
                channels[channel].csr = (channels[channel].csr & ~Self.enable) | Self.complete | Self.busException
                break
            }
            ram[index] = packet[position]
            position += 1
            channels[channel].current[0] += 1
        }
        if position == packet.count {
            channels[channel].saved[1] = channels[channel].current[0]
            if endOfChain { channels[channel].current[0] |= Self.beginningOfPacket }
        }
        ethernetInterrupt(channel, interrupts: &interrupts)
    }

    /// DMA_Reset: every CSR clears; pointers keep their values.
    mutating func reset() {
        for index in channels.indices { channels[index].csr = 0 }
    }

    private mutating func writeCSR(_ value: UInt32, channel: Int, interrupts: inout UInt32) throws {
        var csr = channels[channel].csr
        if value & 0x0010_0000 != 0 { csr &= ~0x0B00_0000 }   // reset: complete, single update, enable
        if value & 0x0002_0000 != 0 { csr |= 0x0200_0000 }    // set single update
        if value & 0x0001_0000 != 0 {                         // set enable
            csr |= 0x0100_0000
            if channel == Self.r2m || channel == Self.m2r {
                let pointers = channels[channel].current
                if pointers[0] == pointers[1] { csr &= ~0x0100_0000 }
            }
        }
        if value & 0x0008_0000 != 0 && csr & 0x0100_0000 != 0 { csr &= ~0x0800_0000 } // clear complete
        channels[channel].csr = csr
        if csr & 0x0800_0000 == 0 { interrupts &= ~Self.layout[channel].interrupt }
        if value & 0x0001_0000 != 0 && (channel == Self.r2m || channel == Self.m2r)
            && channels[Self.r2m].csr & channels[Self.m2r].csr & 0x0100_0000 != 0 {
            throw Unsupported.memoryToMemory
        }
    }
}
