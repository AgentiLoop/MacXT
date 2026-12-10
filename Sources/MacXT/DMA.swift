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
struct DMAController {
    enum Unsupported: Error, CustomStringConvertible {
        case memoryToMemory, unalignedEthernetReceive, unalignedOptical, unalignedSCSI
        var description: String {
            switch self {
            case .memoryToMemory: "Unimplemented DMA memory-to-memory transfer"
            case .unalignedEthernetReceive: "Unimplemented unaligned Ethernet receive DMA buffer"
            case .unalignedOptical: "Unimplemented unaligned optical DMA buffer"
            case .unalignedSCSI: "Unimplemented unaligned SCSI DMA buffer"
            }
        }
    }

    enum Register { case csr, saved(Int), current(Int), initial }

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
    var turbo = false

    private struct Channel {
        var csr: UInt32 = 0
        var saved = [UInt32](repeating: 0, count: 4) // next, limit, start, stop
        var current = [UInt32](repeating: 0, count: 4)
    }
    private var channels = [Channel](repeating: Channel(), count: 12)
    // The optical channel's 16-byte burst FIFO: a burst is gathered before memory is
    // touched, which is what the drive's timing needs.
    private var opticalFIFO = [UInt8](repeating: 0, count: 16)
    private var opticalFIFOSize = 0, opticalFIFOLimit = 0
    private static let optical = 2
    // SCSI receive staging: bursts are 16 bytes; explicit flush writes one longword.
    // How the SCSI channel drives the chip is not in NetBSD's headers; the behaviour
    // here is what the SCSI driver requires: whole bursts while the device keeps taking
    // them, and a flush when it stops.
    private var scsiFIFO: [UInt8] = []
    private var scsiOffset = 0
    private var scsiBurstReady = false
    private var scsiToMemory = false

    private mutating func initializeSCSI(offset: Int = 0) {
        scsiFIFO.removeAll(keepingCapacity: true)
        scsiOffset = offset
        scsiBurstReady = false
    }

    private func scsiEnabled() throws -> Bool {
        guard channels[0].csr & Self.enable != 0, scsiToMemory else { return false }
        guard channels[0].current[0] & 3 == 0, channels[0].current[1] & 15 == 0 else {
            throw Unsupported.unalignedSCSI
        }
        return true
    }

    private mutating func storeSCSIWord(ram: inout [UInt8], interrupts: inout UInt32) -> Bool {
        let address = channels[0].current[0]
        guard address < channels[0].current[1] else { return false }
        guard let index = Self.ramIndex(address, ram: ram), index + 4 <= ram.count else {
            channels[0].csr = (channels[0].csr & ~Self.enable) | Self.complete | Self.busException
            limitInterrupt(0, interrupts: &interrupts)
            return false
        }
        ram.replaceSubrange(index..<index + 4, with: scsiFIFO.prefix(4))
        scsiFIFO.removeFirst(4)
        channels[0].current[0] += 4
        return true
    }

    /// Services at most one burst per bus tick, including a retained full burst after
    /// the ESP has finished. Returns true on a new full burst for the ESP status latch.
    mutating func scsiReceive(nextByte: () -> UInt8?, ram: inout [UInt8],
                              interrupts: inout UInt32) throws -> Bool {
        guard try scsiEnabled() else { return false }
        var filled = false
        if !scsiBurstReady {
            while scsiOffset + scsiFIFO.count < 16, let byte = nextByte() { scsiFIFO.append(byte) }
            if scsiOffset + scsiFIFO.count == 16 { scsiBurstReady = true; filled = true }
        }
        if scsiBurstReady {
            while scsiFIFO.count >= 4 {
                if !storeSCSIWord(ram: &ram, interrupts: &interrupts) { break }
            }
            if scsiFIFO.isEmpty { scsiOffset = 0; scsiBurstReady = false }
        }
        limitInterrupt(0, interrupts: &interrupts)
        return filled
    }

    /// Memory to the device: at most one 16-byte burst per bus tick.
    /// `accept` returns false once the device takes no more. The transfer
    /// follows the SCSI phase, not the channel's direction bit. Returns true on a new
    /// full burst for the ESP status latch.
    mutating func scsiSend(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard channels[0].csr & Self.enable != 0 else { return false }
        guard channels[0].current[0] & 3 == 0, channels[0].current[1] & 15 == 0 else { throw Unsupported.unalignedSCSI }
        var filled = false
        if !scsiBurstReady {
            while channels[0].current[0] < channels[0].current[1] && scsiOffset + scsiFIFO.count < 16 {
                guard let index = Self.ramIndex(channels[0].current[0], ram: ram), index + 4 <= ram.count else {
                    channels[0].csr = (channels[0].csr & ~Self.enable) | Self.complete | Self.busException
                    break
                }
                scsiFIFO.append(contentsOf: ram[index..<index + 4])
                channels[0].current[0] += 4
            }
            if scsiOffset + scsiFIFO.count == 16 { scsiBurstReady = true; filled = true }
        }
        if scsiBurstReady {
            while let byte = scsiFIFO.first, accept(byte) { scsiFIFO.removeFirst() }
            if scsiFIFO.isEmpty { scsiOffset = 0; scsiBurstReady = false }
        }
        limitInterrupt(0, interrupts: &interrupts)
        return filled
    }

    /// The floppy controller's use of the SCSI channel, toward memory (the floppy_select
    /// path): whole 16-byte bursts for as long as
    /// `nextByte` fills them and the channel has room. A burst the channel has no room for
    /// stays in the FIFO.
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard channels[0].csr & Self.enable != 0 else { return }
        guard channels[0].current[0] & 3 == 0, channels[0].current[1] & 15 == 0 else { throw Unsupported.unalignedSCSI }
        while channels[0].csr & Self.enable != 0 {
            if !scsiBurstReady {
                while scsiFIFO.count < 16, let byte = nextByte() { scsiFIFO.append(byte) }
                guard scsiFIFO.count == 16 else { break }
                scsiBurstReady = true
            }
            while scsiFIFO.count >= 4 {
                if !storeSCSIWord(ram: &ram, interrupts: &interrupts) { break }
            }
            guard scsiFIFO.isEmpty else { break }
            scsiBurstReady = false
        }
        limitInterrupt(0, interrupts: &interrupts)
    }

    /// The same from memory: bursts of 16 bytes, each handed on
    /// while `accept` takes them. A burst already taken from memory is handed on even
    /// after the channel has finished.
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {
        guard channels[0].csr & Self.enable != 0 || scsiBurstReady else { return }
        guard channels[0].current[0] & 3 == 0, channels[0].current[1] & 15 == 0 else { throw Unsupported.unalignedSCSI }
        while (channels[0].csr & Self.enable != 0 && channels[0].current[0] < channels[0].current[1]) || scsiBurstReady {
            if !scsiBurstReady {
                while channels[0].current[0] < channels[0].current[1] && scsiFIFO.count < 16 {
                    guard let index = Self.ramIndex(channels[0].current[0], ram: ram), index + 4 <= ram.count else {
                        channels[0].csr = (channels[0].csr & ~Self.enable) | Self.complete | Self.busException
                        break
                    }
                    scsiFIFO.append(contentsOf: ram[index..<index + 4])
                    channels[0].current[0] += 4
                }
                guard scsiFIFO.count == 16 else { break }
                scsiBurstReady = true
            }
            while let byte = scsiFIFO.first, accept(byte) { scsiFIFO.removeFirst() }
            guard scsiFIFO.isEmpty else { break }
            scsiBurstReady = false
        }
        limitInterrupt(0, interrupts: &interrupts)
    }

    /// True while `scsiReceive` would change nothing with no byte arriving from the
    /// controller: the channel is off, or on with its FIFO empty and nothing to report.
    var scsiIdle: Bool {
        let channel = channels[0]
        if channel.csr & Self.enable == 0 { return true }
        return scsiFIFO.isEmpty && !scsiBurstReady && channel.csr & Self.complete == 0
            && channel.current[0] != channel.current[1]
            && channel.current[0] & 3 == 0 && channel.current[1] & 15 == 0
    }

    /// Flush strobe pads a short word with zeros; even an empty FIFO writes a zero
    /// word while enabled. Neither padding nor flushing consumes the ESP count.
    /// A turbo board instead writes up to one 16-byte burst a byte at a time, zeros once
    /// the FIFO is empty, with no alignment rule — the turbo channel's own flush.
    mutating func scsiFlush(ram: inout [UInt8], interrupts: inout UInt32) throws {
        if turbo {
            guard channels[0].csr & Self.enable != 0, scsiToMemory else { return }
            for _ in 0..<16 where channels[0].current[0] < channels[0].current[1] {
                guard let index = Self.ramIndex(channels[0].current[0], ram: ram) else {
                    channels[0].csr = (channels[0].csr & ~Self.enable) | Self.complete | Self.busException
                    break
                }
                ram[index] = scsiFIFO.isEmpty ? 0 : scsiFIFO.removeFirst()
                channels[0].current[0] += 1
            }
            if scsiFIFO.isEmpty { scsiOffset = 0; scsiBurstReady = false }
            limitInterrupt(0, interrupts: &interrupts)
            return
        }
        guard try scsiEnabled(), channels[0].current[0] < channels[0].current[1] else { return }
        while scsiFIFO.count < 4 { scsiFIFO.append(0) }
        _ = storeSCSIWord(ram: &ram, interrupts: &interrupts)
        if scsiFIFO.isEmpty { scsiOffset = 0; scsiBurstReady = false }
        limitInterrupt(0, interrupts: &interrupts)
    }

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
        case .initial: channels[channel].current[0] // The init buffer reads back next.
        }
    }

    mutating func writeLong(_ value: UInt32, channel: Int, register: Register, interrupts: inout UInt32) throws {
        switch register {
        case .saved(let index): channels[channel].saved[index] = value
        case .current(let index): channels[channel].current[index] = value
        case .initial:
            channels[channel].current[0] = value
            if channel == 0 { initializeSCSI(offset: Int(value & 15)) }
        case .csr: try writeCSR(value, channel: channel, interrupts: &interrupts)
        }
    }

    private static let ethernetTransmit = 7, ethernetReceive = 8
    private static let enable: UInt32 = 0x0100_0000, singleUpdate: UInt32 = 0x0200_0000
    private static let complete: UInt32 = 0x0800_0000, busException: UInt32 = 0x1000_0000
    // Ethernet pointer flags: end and beginning of packet, in the low bits of the
    // pointer where the hardware keeps them.
    private static let endOfPacket: UInt32 = 0x8000_0000, beginningOfPacket: UInt32 = 0x4000_0000

    /// The RAM index of a DMA address, or nil where a real channel would
    /// bus-error. Only main memory is a DMA target here.
    private static func ramIndex(_ address: UInt32, ram: [UInt8]) -> Int? {
        let index = Int(address) - Int(NeXTBus.ramBase)
        return ram.indices.contains(index) ? index : nil
    }

    /// COMPLETE, then chain to start/stop or disable.
    private mutating func ethernetInterrupt(_ channel: Int, interrupts: inout UInt32) {
        channels[channel].csr |= Self.complete
        if channels[channel].csr & Self.singleUpdate != 0 {
            channels[channel].current[0] = channels[channel].current[2]
            channels[channel].current[1] = channels[channel].current[3]
            if turbo { channels[channel].saved[0] = channels[channel].current[0] }
            channels[channel].csr &= ~Self.singleUpdate
        } else {
            channels[channel].csr &= ~Self.enable
        }
        interrupts |= Self.layout[channel].interrupt
    }

    /// Turbo boards: the last received frame's end modulo 16 (Ethernet register 7), and
    /// the receive channel's saved limit, which they read at $02004050 — the saved-limit
    /// slot of the receive channel, `DD_SAVED_LIMIT` of `nextdmareg.h` at $02004000 +
    /// $150 − $110, which is NetBSD's address; what the turbo boards keep there is theirs.
    private(set) var ethernetSavedNibble: UInt8 = 0
    /// Set when the guest writes the CSR of an Ethernet channel: there may be a buffer
    /// to fill or a frame to send. Cleared by whoever acts on it.
    var ethernetStarted = false
    /// The receive channel is enabled and has the buffer after the current one too.
    var ethernetReceiveArmed: Bool {
        channels[Self.ethernetReceive].csr & (Self.enable | Self.singleUpdate) == Self.enable | Self.singleUpdate
    }
    var ethernetSavedLimit: UInt32 { channels[Self.ethernetReceive].saved[1] }

    /// Appends next..limit (without its flag bits) to `buffer`,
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
            let count = min(Int(limit - channels[channel].current[0]), ram.count - index, 0x1_0000 - buffer.count)
            buffer.append(contentsOf: ram[index..<index + count])
            channels[channel].current[0] += UInt32(count)
        }
        let packetDone = channels[channel].current[1] & Self.endOfPacket != 0
        ethernetInterrupt(channel, interrupts: &interrupts)
        return packetDone
    }

    /// Stores `packet[position...]` from next up to limit and
    /// advances `position`. Returns without effect when the channel is disabled.
    mutating func ethernetReceive(_ packet: [UInt8], position: inout Int, endOfChain: Bool,
                                  ram: inout [UInt8], interrupts: inout UInt32) throws {
        let channel = Self.ethernetReceive
        guard channels[channel].csr & Self.enable != 0 else { return }
        if channels[channel].current[0] % 16 != 0 || channels[channel].current[1] % 16 != 0 {
            throw Unsupported.unalignedEthernetReceive // No documented behaviour to follow.
        }
        if position == 0 { channels[channel].saved[0] = channels[channel].current[0] }
        while channels[channel].current[0] < channels[channel].current[1] && position < packet.count {
            guard let index = Self.ramIndex(channels[channel].current[0], ram: ram) else {
                channels[channel].csr = (channels[channel].csr & ~Self.enable) | Self.complete | Self.busException
                break
            }
            let count = min(Int(channels[channel].current[1] - channels[channel].current[0]),
                            ram.count - index, packet.count - position)
            ram.replaceSubrange(index..<index + count, with: packet[position..<position + count])
            position += count
            channels[channel].current[0] += UInt32(count)
        }
        if position == packet.count {
            channels[channel].saved[1] = channels[channel].current[0]
            if turbo {
                // The next pointer moves on to the next 16-byte boundary unless chaining.
                let nibble = channels[channel].current[0] % 16
                ethernetSavedNibble = UInt8(nibble)
                if channels[channel].csr & Self.singleUpdate == 0 {
                    channels[channel].current[0] -= nibble
                    if channels[channel].current[0] < channels[channel].current[1] { channels[channel].current[0] += 16 }
                }
            }
            if endOfChain { channels[channel].current[0] |= Self.beginningOfPacket }
        }
        ethernetInterrupt(channel, interrupts: &interrupts)
    }

    /// At the limit set COMPLETE and chain or disable; interrupt on COMPLETE.
    private mutating func limitInterrupt(_ channel: Int, interrupts: inout UInt32) {
        if channels[channel].current[0] == channels[channel].current[1] {
            channels[channel].csr |= Self.complete
            if channels[channel].csr & Self.singleUpdate != 0 {
                channels[channel].current[0] = channels[channel].current[2]
                channels[channel].current[1] = channels[channel].current[3]
                channels[channel].csr &= ~Self.singleUpdate
            } else {
                channels[channel].csr &= ~Self.enable
            }
        }
        if channels[channel].csr & Self.complete != 0 { interrupts |= Self.layout[channel].interrupt }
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
    mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws {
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
    mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8],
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
    mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int> {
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
    var dspReady: Bool {
        channels[Self.dsp].csr & Self.enable != 0 && channels[Self.dsp].current[0] < channels[Self.dsp].current[1]
    }

    /// One byte between memory and the DSP host port, `toMemory` or from it, at the
    /// channel's next pointer. Returns the byte read (zero when writing or on a bus error),
    /// and true for `blockEnd` when the transfer reached the limit — "dma complete when
    /// next == limit" (NetBSD nextdmareg.h, dd_limit), which sets COMPLETE and the
    /// channel's interrupt. The register sequence is the User's Manual's (10.2.3.2.6,
    /// quoted in DSPBoard.swift). How the board pairs that with its own channel is in no
    /// manual consulted; `dspDMAToMemory` and `dspUnpackedDMALayout` hold it.
    mutating func dspByte(_ byte: UInt8, toMemory: Bool, ram: inout [UInt8],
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
    var sccTransmitReady: Bool {
        channels[Self.scc].csr & Self.enable != 0 && !sccToMemory
            && channels[Self.scc].current[0] < channels[Self.scc].current[1]
    }

    /// The next byte from memory for the SCC's transmitter, nil on a bus error. The last
    /// byte before the limit ends the block as `dspByte` does.
    mutating func sccTransmitByte(ram: [UInt8], interrupts: inout UInt32) -> UInt8? {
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
    mutating func videoRetrace(interrupts: inout UInt32) {
        guard channels[Self.video].current[1] == 0xEA else { return }
        channels[Self.video].csr |= Self.complete
        interrupts |= Self.layout[Self.video].interrupt
    }

    /// DMA_Reset: every CSR clears; pointers keep their values.
    mutating func reset() {
        for index in channels.indices { channels[index].csr = 0 }
        soundOutSent = false
        initializeSCSI()
        scsiToMemory = false
        sccToMemory = false
    }

    private mutating func writeCSR(_ value: UInt32, channel: Int, interrupts: inout UInt32) throws {
        var csr = channels[channel].csr
        // Turbo boards reset the buffers with bit
        // $00800000 instead of $00200000, clear COMPLETE whether or not the channel is
        // enabled, and have no memory-to-memory transfer.
        let initializesBuffers = value & (turbo ? 0x0080_0000 : 0x0020_0000) != 0
        if channel == 0 {
            scsiToMemory = value & 0x0004_0000 != 0
            if initializesBuffers { initializeSCSI() }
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
