import NeXTOpticalController
import Intel82077
import MB8795Ethernet
import NeXTKMS

/// Fujitsu MB610313 DMA controller register storage: one CSR per channel at
/// $02000000 + base and the next/limit/start/stop (plus saved and init) pointers at
/// $02004000 + base.
///
/// The addresses and the CSR bits are NetBSD's `sys/arch/next68k/`, which documents the
/// hardware rather than an emulation of it. `include/cpu.h` names every channel — SCSI
/// at $02000010, sound out $40, the optical disk $50, sound in $80, the printer $90, the
/// SCC $C0, the DSP $D0, Ethernet transmit $110 and receive $150, video $180, R2M $1C0
/// and M2R $1D0 — and carries the warning this file obeys: "DMA control/status (writes
/// MUST be 32-bit)". A CSR also answers at its first byte (`BoardRegisters.readDMAByte`);
/// other narrower accesses stay unmapped host diagnostics.
///
/// `dev/nextdmareg.h` gives the pointer block as offsets from a channel's CSR —
/// `DD_SAVED_NEXT = DD_CSR + sizeof(int) + 0x3fec`, then saved limit, start and stop, then
/// the live next, limit, start and stop a long apart, and `DD_NEXT_INITBUF` a further
/// `0x1f0` on — which places the saved pointers of the SCSI channel at $02004000 exactly,
/// and is where this file's $02004000 + base comes from. The same header gives the CSR:
/// ENABLE $01000000, SUPDATE $02000000, READ $04000000, COMPLETE $08000000 and BUSEXC
/// $10000000 for the state, SETENABLE $00010000, SETSUPDATE $00020000, SETREAD $00040000,
/// SETWRITE 0, CLRCOMPLETE $00080000, RESET $00100000, INITBUF $00200000 and
/// INITBUFTURBO $00800000 for the commands.
///
/// The decode mask $1EFFF ignores address bit 12. Only the SCSI, Ethernet and optical
/// channels transfer, to and from main memory; memory-to-memory transfers throw. How
/// each of those drives its device — the order of its bursts, when it flushes, what it
/// does with a partial one — is in no manual this project holds. Those places say what the
/// channel does and name the test that holds it there.
public struct DMAController: EthernetDMA, SoundOutputDMA, FloppyDMA, OpticalDMA {
    public var transmitBusException: Bool { channels[Self.ethernetTransmit].csr & Self.busException != 0 }

    public enum Unsupported: Error, CustomStringConvertible {
        case memoryToMemory, unalignedEthernetReceive, unalignedOptical, unalignedSCSI
        public var description: String {
            switch self {
            case .memoryToMemory: "Unimplemented DMA memory-to-memory transfer"
            case .unalignedEthernetReceive: "Unimplemented unaligned Ethernet receive DMA buffer"
            case .unalignedOptical: "Unimplemented unaligned optical DMA buffer"
            case .unalignedSCSI: "Unimplemented unaligned SCSI DMA buffer"
            }
        }
    }

    public enum Register { case csr, saved(Int), current(Int), initial }

    // base, has saved pointers, has init register, interrupt status bit.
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
    private static let soundOut = 1, video = 9, r2m = 10, m2r = 11
    private var soundOutSent = false
    /// Set on turbo boards, whose CSR commands and SCSI flush differ.
    public var turbo = false

    struct Channel {
        var csr: UInt32 = 0
        var saved = [UInt32](repeating: 0, count: 4) // next, limit, start, stop
        var current = [UInt32](repeating: 0, count: 4)

        /// At the limit set COMPLETE and chain or disable; interrupt on COMPLETE.
        mutating func limitInterrupt(interrupt: UInt32, interrupts: inout UInt32) {
            if current[0] == current[1] {
                csr |= DMAController.complete
                if csr & DMAController.singleUpdate != 0 {
                    current[0] = current[2]
                    current[1] = current[3]
                    csr &= ~DMAController.singleUpdate
                } else {
                    csr &= ~DMAController.enable
                }
            }
            if csr & DMAController.complete != 0 { interrupts |= interrupt }
        }
    }
    private var channels = [Channel](repeating: Channel(), count: 12)
    // The optical channel's 16-byte burst FIFO: a burst is gathered before memory is
    // touched, which is what the drive's timing needs.
    private var opticalFIFO = [UInt8](repeating: 0, count: 16)
    private var opticalFIFOSize = 0, opticalFIFOLimit = 0
    private static let optical = 2
    public static var scsiInterrupt: UInt32 { layout[0].interrupt }
    private var scsi = SCSIDMA()

    /// Main memory, the only DMA target modeled: NetBSD next68k's NEXT_P_MAINMEM.
    public static let ramBase: UInt32 = 0x0400_0000

    public init() {}

    public mutating func scsiReceive(nextByte: () -> UInt8?, ram: inout [UInt8],
                              interrupts: inout UInt32) throws -> Bool {
        try scsi.scsiReceive(channel: &channels[0], nextByte: nextByte, ram: &ram, interrupts: &interrupts)
    }

    public mutating func scsiSend(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws -> Bool {
        try scsi.scsiSend(channel: &channels[0], accept: accept, ram: ram, interrupts: &interrupts)
    }

    public mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws {
        try scsi.floppyToMemory(channel: &channels[0], nextByte: nextByte, ram: &ram, interrupts: &interrupts)
    }

    public mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {
        try scsi.floppyFromMemory(channel: &channels[0], accept: accept, ram: ram, interrupts: &interrupts)
    }

    public var scsiIdle: Bool { scsi.scsiIdle(channel: channels[0]) }

    public mutating func scsiFlush(ram: inout [UInt8], interrupts: inout UInt32) throws {
        try scsi.scsiFlush(channel: &channels[0], turbo: turbo, ram: &ram, interrupts: &interrupts)
    }

    /// The channel and register at a device-bank address ($02000000–$0201FFFF), if any.
    public static func register(at address: UInt32) -> (channel: Int, register: Register)? {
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

    public func readLong(channel: Int, register: Register) -> UInt32 {
        switch register {
        case .csr: channels[channel].csr
        case .saved(let index): channels[channel].saved[index]
        case .current(let index): channels[channel].current[index]
        case .initial: channels[channel].current[0] // The init buffer reads back next.
        }
    }

    public mutating func writeLong(_ value: UInt32, channel: Int, register: Register, interrupts: inout UInt32) throws {
        switch register {
        case .saved(let index): channels[channel].saved[index] = value
        case .current(let index): channels[channel].current[index] = value
        case .initial:
            channels[channel].current[0] = value
            if channel == 0 { scsi.initializeSCSI(offset: Int(value & 15)) }
        case .csr: try writeCSR(value, channel: channel, interrupts: &interrupts)
        }
    }

    private static let ethernetTransmit = 7, ethernetReceive = 8
    static let enable: UInt32 = 0x0100_0000, singleUpdate: UInt32 = 0x0200_0000
    static let complete: UInt32 = 0x0800_0000, busException: UInt32 = 0x1000_0000
    // Ethernet pointer flags: end and beginning of packet, in the low bits of the
    // pointer where the hardware keeps them.
    private static let endOfPacket: UInt32 = 0x8000_0000, beginningOfPacket: UInt32 = 0x4000_0000

    /// The RAM index of a DMA address, or nil where a real channel would
    /// bus-error. Only main memory is a DMA target here.
    static func ramIndex(_ address: UInt32, ram: [UInt8]) -> Int? {
        let index = Int(address) - Int(Self.ramBase)
        return ram.indices.contains(index) ? index : nil
    }

    /// Finish one descriptor. Faults stop at the failing address without consuming
    /// the queued descriptor; successful completion may advance to start/stop.
    private mutating func finishEthernet(_ index: Int, fault: Bool, interrupts: inout UInt32) {
        var channel = channels[index]
        channel.csr |= Self.complete
        if fault {
            channel.csr = (channel.csr | Self.busException) & ~Self.enable
        } else if channel.csr & Self.singleUpdate == 0 {
            channel.csr &= ~Self.enable
        } else {
            channel.current.replaceSubrange(0...1, with: channel.current[2...3])
            channel.csr &= ~Self.singleUpdate
            // Retained Turbo compatibility convention, not specified by nextdmareg.h.
            if turbo { channel.saved[0] = channel.current[0] }
        }
        channels[index] = channel
        interrupts |= Self.layout[index].interrupt
    }

    public private(set) var ethernetSavedNibble: UInt8 = 0
    public var ethernetStarted = false
    public var ethernetReceiveArmed: Bool {
        channels[Self.ethernetReceive].csr & (Self.enable | Self.singleUpdate) == Self.enable | Self.singleUpdate
    }
    public var ethernetSavedLimit: UInt32 { channels[Self.ethernetReceive].saved[1] }

    /// One bounded descriptor read. Pointer layout and completion flags follow
    /// NetBSD sys/arch/next68k/dev/nextdmareg.h; the 64 KiB cap is emulator policy.
    public mutating func ethernetTransmit(into buffer: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool? {
        let index = Self.ethernetTransmit
        let descriptor = channels[index]
        guard descriptor.csr & Self.enable != 0 else { return nil }
        let address = descriptor.current[0]
        let limit = descriptor.current[1] & ~(Self.endOfPacket | Self.beginningOfPacket)
        if buffer.isEmpty { channels[index].saved[0] = address }
        let requested = limit >= address ? Int(limit - address) : 0
        let start = Self.ramIndex(address, ram: ram)
        let available = start.map { ram.count - $0 } ?? 0
        let count = min(requested, available, max(0, 0x1_0000 - buffer.count))
        if let start, count > 0 { buffer.append(contentsOf: ram[start..<start + count]) }
        channels[index].current[0] = address + UInt32(count)
        let fault = limit < address || count != requested
        finishEthernet(index, fault: fault, interrupts: &interrupts)
        return !fault && descriptor.current[1] & Self.endOfPacket != 0
    }

    /// One bounded descriptor write; saved-limit records the exact packet endpoint.
    /// Turbo rounding and the chained-packet flag remain explicit compatibility
    /// policy: no independently verified hardware description covers those details.
    public mutating func ethernetReceive(_ packet: [UInt8], position: inout Int, endOfChain: Bool,
                                  ram: inout [UInt8], interrupts: inout UInt32) throws {
        let index = Self.ethernetReceive
        let descriptor = channels[index]
        guard descriptor.csr & Self.enable != 0 else { return }
        let address = descriptor.current[0], limit = descriptor.current[1]
        guard address & 15 == 0, limit & 15 == 0 else { throw Unsupported.unalignedEthernetReceive }
        if position == 0 { channels[index].saved[0] = address }
        let requested = limit >= address ? min(Int(limit - address), packet.count - position) : 0
        let start = Self.ramIndex(address, ram: ram)
        let count = min(requested, start.map { ram.count - $0 } ?? 0)
        if let start, count > 0 {
            ram.replaceSubrange(start..<start + count, with: packet[position..<position + count])
        }
        position += count
        let endpoint = address + UInt32(count)
        channels[index].current[0] = endpoint
        let fault = limit < address || count != requested
        if !fault && position == packet.count {
            channels[index].saved[1] = endpoint
            if turbo {
                ethernetSavedNibble = UInt8(endpoint & 15)
                if descriptor.csr & Self.singleUpdate == 0 {
                    // Includes the historical extra burst on an aligned endpoint
                    // below limit. Keep until hardware evidence resolves it.
                    channels[index].current[0] = min(limit, (endpoint & ~15) + 16)
                }
            }
            if endOfChain { channels[index].current[0] |= Self.beginningOfPacket }
        }
        finishEthernet(index, fault: fault, interrupts: &interrupts)
    }


    private mutating func limitInterrupt(_ channel: Int, interrupts: inout UInt32) {
        channels[channel].limitInterrupt(interrupt: Self.layout[channel].interrupt, interrupts: &interrupts)
    }

    private func readRAMLong(_ address: UInt32, ram: [UInt8]) -> UInt32? {
        guard let index = Self.ramIndex(address, ram: ram), index + 4 <= ram.count else { return nil }
        return ram[index..<index + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }

    private mutating func opticalPrologue() throws -> Bool {
        let channel = channels[Self.optical]
        guard channel.csr & Self.enable != 0 else { return false }
        if channel.current[1] % 16 != 0 || channel.current[0] % 4 != 0 { throw Unsupported.unalignedOptical }
        return true
    }

    private mutating func opticalBusException() {
        channels[Self.optical].csr = (channels[Self.optical].csr & ~Self.enable) | Self.complete | Self.busException
    }

    /// Memory to the ECC buffer in 16-byte bursts, on the optical disk channel at $50.
    public mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws {
        guard try opticalPrologue() else { return }
        let c = Self.optical
        transfer: while channels[c].current[0] < channels[c].current[1] {
            if opticalFIFOLimit < 16 {
                while channels[c].current[0] < channels[c].current[1] && opticalFIFOLimit < 16 {
                    guard let value = readRAMLong(channels[c].current[0], ram: ram) else {
                        opticalBusException()
                        break transfer
                    }
                    for byte in 0..<4 { opticalFIFO[opticalFIFOLimit + byte] = UInt8(truncatingIfNeeded: value >> (24 - 8 * byte)) }
                    channels[c].current[0] += 4
                    opticalFIFOLimit += 4
                    opticalFIFOSize += 4
                }
            }
            if opticalFIFOLimit < 16 { break }
            while opticalFIFOSize > 0 && buffer.size < buffer.limit {
                buffer.data[buffer.size] = opticalFIFO[opticalFIFOLimit - opticalFIFOSize]
                buffer.size += 1
                opticalFIFOSize -= 1
            }
            if opticalFIFOSize > 0 { break }
            opticalFIFOLimit = opticalFIFOSize
        }
        limitInterrupt(c, interrupts: &interrupts)
    }

    /// The ECC buffer to memory in 16-byte bursts, on the optical disk channel at $50.
    public mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8],
                               interrupts: inout UInt32) throws {
        guard try opticalPrologue() else { return }
        let c = Self.optical
        transfer: while channels[c].current[0] <= channels[c].current[1] {
            if opticalFIFOLimit < 16 {
                while opticalFIFOLimit < 16 && buffer.size > 0 {
                    opticalFIFO[opticalFIFOLimit] = buffer.data[buffer.limit - buffer.size]
                    buffer.size -= 1
                    opticalFIFOLimit += 1
                    opticalFIFOSize += 1
                }
            }
            if opticalFIFOLimit < 16 { break }
            while channels[c].current[0] < channels[c].current[1] && opticalFIFOSize > 0 {
                guard let index = Self.ramIndex(channels[c].current[0], ram: ram), index + 4 <= ram.count else {
                    opticalBusException()
                    break transfer
                }
                let start = 16 - opticalFIFOSize
                ram.replaceSubrange(index..<index + 4, with: opticalFIFO[start..<start + 4])
                channels[c].current[0] += 4
                opticalFIFOSize -= 4
            }
            if opticalFIFOSize > 0 { break }
            opticalFIFOLimit = opticalFIFOSize
        }
        limitInterrupt(c, interrupts: &interrupts)
    }

    /// One sound-out request, in the order the sound driver expects: first the interrupt
    /// for the buffer handed over last time, then up to 2048 bytes from next toward limit.
    /// Returns where in `ram` the bytes taken are; an empty range when there were none.
    public mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int> {
        let channel = Self.soundOut
        if soundOutSent {
            soundOutSent = false
            if channels[channel].csr & Self.enable != 0 { limitInterrupt(channel, interrupts: &interrupts) }
        }
        guard channels[channel].csr & Self.enable != 0 else { return 0..<0 }
        channels[channel].current[0] &= ~3
        channels[channel].current[1] &= ~3
        let next = channels[channel].current[0], limit = channels[channel].current[1]
        guard next < limit else { return 0..<0 }
        let count = min(limit - next, 2048)
        guard let start = Self.ramIndex(next, ram: ram), Self.ramIndex(next + count - 1, ram: ram) != nil else {
            channels[channel].csr = (channels[channel].csr & ~Self.enable) | Self.complete | Self.busException
            return 0..<0
        }
        channels[channel].current[0] = next + count
        soundOutSent = true
        return start..<start + Int(count)
    }

    private static let dsp = 6

    /// The DSP channel is enabled with bytes left before its limit.
    public var dspReady: Bool {
        channels[Self.dsp].csr & Self.enable != 0 && channels[Self.dsp].current[0] < channels[Self.dsp].current[1]
    }

    /// One byte between memory and the DSP host port, `toMemory` or from it, at the
    /// channel's next pointer. Returns the byte read (zero when writing or on a bus error),
    /// and true for `blockEnd` when the transfer reached the limit — "dma complete when
    /// next == limit" (NetBSD nextdmareg.h, dd_limit), which sets COMPLETE and the
    /// channel's interrupt. The register sequence is the User's Manual's (10.2.3.2.6,
    /// quoted in DSPBoard.swift). How the board pairs that with its own channel is in no
    /// manual consulted; `dspDMAToMemory` and `dspUnpackedDMALayout` hold it.
    public mutating func dspByte(_ byte: UInt8, toMemory: Bool, ram: inout [UInt8],
                          interrupts: inout UInt32) -> (byte: UInt8, blockEnd: Bool) {
        let c = Self.dsp
        guard dspReady else { return (0, false) }
        var value: UInt8 = 0
        guard let index = Self.ramIndex(channels[c].current[0], ram: ram) else {
            channels[c].csr = (channels[c].csr & ~Self.enable) | Self.complete | Self.busException
            return (0, false)
        }
        if toMemory { ram[index] = byte } else { value = ram[index] }
        channels[c].current[0] += 1
        let end = channels[c].current[0] == channels[c].current[1]
        if end { limitInterrupt(c, interrupts: &interrupts) }
        return (value, end)
    }

    private static let scc = 5
    // The direction last written to the SCC channel's CSR, as `scsiToMemory`.
    private var sccToMemory = false

    /// The SCC channel is enabled toward the device with bytes left before its limit.
    public var sccTransmitReady: Bool {
        channels[Self.scc].csr & Self.enable != 0 && !sccToMemory
            && channels[Self.scc].current[0] < channels[Self.scc].current[1]
    }

    /// The next byte from memory for the SCC's transmitter, nil on a bus error. The last
    /// byte before the limit ends the block as `dspByte` does.
    public mutating func sccTransmitByte(ram: [UInt8], interrupts: inout UInt32) -> UInt8? {
        let c = Self.scc
        guard sccTransmitReady else { return nil }
        guard let index = Self.ramIndex(channels[c].current[0], ram: ram) else {
            channels[c].csr = (channels[c].csr & ~Self.enable) | Self.complete | Self.busException
            return nil
        }
        channels[c].current[0] += 1
        limitInterrupt(c, interrupts: &interrupts)
        return ram[index]
    }

    /// The vertical retrace interrupt of monochrome boards. The guest
    /// arms it by writing $EA to the video channel's limit register and releases it by
    /// clearing COMPLETE through the CSR. No documentation consulted describes the
    /// convention; other limit values are not modelled.
    public mutating func videoRetrace(interrupts: inout UInt32) {
        guard channels[Self.video].current[1] == 0xEA else { return }
        channels[Self.video].csr |= Self.complete
        interrupts |= Self.layout[Self.video].interrupt
    }

    /// DMA_Reset: every CSR clears; pointers keep their values.
    public mutating func reset() {
        for index in channels.indices { channels[index].csr = 0 }
        soundOutSent = false
        scsi.initializeSCSI()
        scsi.scsiToMemory = false
        sccToMemory = false
    }

    private mutating func writeCSR(_ value: UInt32, channel: Int, interrupts: inout UInt32) throws {
        var csr = channels[channel].csr
        // Turbo boards reset the buffers with bit
        // $00800000 instead of $00200000, clear COMPLETE whether or not the channel is
        // enabled, and have no memory-to-memory transfer.
        let initializesBuffers = value & (turbo ? 0x0080_0000 : 0x0020_0000) != 0
        if channel == 0 {
            scsi.scsiToMemory = value & 0x0004_0000 != 0
            if initializesBuffers { scsi.initializeSCSI() }
        }
        if channel == Self.scc { sccToMemory = value & 0x0004_0000 != 0 }
        if value & 0x0010_0000 != 0 { csr &= ~0x0B00_0000 }   // reset: complete, single update, enable
        if initializesBuffers && channel == Self.optical {
            opticalFIFOSize = 0
            opticalFIFOLimit = 0
        }
        if value & 0x0002_0000 != 0 { csr |= 0x0200_0000 }    // set single update
        let memoryToMemory = !turbo && (channel == Self.r2m || channel == Self.m2r)
        if value & 0x0001_0000 != 0 {                         // set enable
            csr |= 0x0100_0000
            if memoryToMemory {
                let pointers = channels[channel].current
                if pointers[0] == pointers[1] { csr &= ~0x0100_0000 }
            }
        }
        if value & 0x0008_0000 != 0 && (turbo || csr & 0x0100_0000 != 0) { csr &= ~0x0800_0000 } // clear complete
        channels[channel].csr = csr
        if channel == Self.ethernetTransmit || channel == Self.ethernetReceive { ethernetStarted = true }
        if csr & 0x0800_0000 == 0 { interrupts &= ~Self.layout[channel].interrupt }
        if value & 0x0001_0000 != 0 && memoryToMemory
            && channels[Self.r2m].csr & channels[Self.m2r].csr & 0x0100_0000 != 0 {
            throw Unsupported.memoryToMemory
        }
    }
}
