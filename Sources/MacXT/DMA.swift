/// Fujitsu MB610313 DMA controller register storage: one CSR per channel at
/// $02000000 + base and the next/limit/start/stop (plus saved and init) pointers at
/// $02004000 + base. Reference: Previous src/dma.c 33–360 and src/ioMemTabNEXT.c 37–152
/// (itomato mirror HEAD 3c34677); emulator evidence, not NeXT hardware documentation.
/// The decode mask $1EFFF ignores address bit 12. Registers are 32-bit only ("writes MUST
/// be 32-bit"); narrower accesses stay unmapped host diagnostics. No transfer runs: no
/// device requests DMA yet, so COMPLETE never sets. Memory-to-memory transfers throw.
struct DMAController {
    enum Unsupported: Error, CustomStringConvertible {
        case memoryToMemory
        var description: String { "Unimplemented DMA memory-to-memory transfer" }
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
