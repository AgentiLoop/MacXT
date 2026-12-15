import Intel82077
import MB8795Ethernet
import NeXTKMS
import NeXTOpticalController

/// The NeXT board's integrated DMA controller (Fujitsu MB610313): twelve channels of CSR and
/// pointer registers, and the data paths of the channels that move bytes.
public struct DMAController: EthernetDMA, SoundOutputDMA, FloppyDMA, OpticalDMA {
    public enum Unsupported: Error, CustomStringConvertible {
        case memoryToMemory, unalignedEthernetReceive, unalignedOptical, unalignedSCSI

        public var description: String {
            let what = switch self {
            case .memoryToMemory: "DMA memory-to-memory transfer"
            case .unalignedEthernetReceive: "unaligned Ethernet receive DMA buffer"
            case .unalignedOptical: "unaligned optical DMA buffer"
            case .unalignedSCSI: "unaligned SCSI DMA buffer"
            }
            return "Unimplemented " + what
        }
    }

    public enum Register { case csr, saved(Int), current(Int), initial }

    public static let ramBase: UInt32 = 0x0400_0000
    public static var scsiInterrupt: UInt32 { Port.table[Port.scsi].interrupt }

    public var turbo = false
    public private(set) var ethernetSavedNibble: UInt8 = 0
    public var ethernetStarted = false

    // MARK: Channel model

    /// Where a channel's registers sit and which line it raises.
    struct Port {
        let base: UInt32
        let hasSaved: Bool
        let hasInitial: Bool
        let interrupt: UInt32

        static let scsi = 0, soundOut = 1, optical = 2, scc = 5, dsp = 6
        static let ethernetTransmit = 7, ethernetReceive = 8, video = 9, r2m = 10, m2r = 11

        static let table: [Port] = [
            Port(base: 0x010, hasSaved: true, hasInitial: true, interrupt: 0x0400_0000),
            Port(base: 0x040, hasSaved: true, hasInitial: true, interrupt: 0x0080_0000),
            Port(base: 0x050, hasSaved: false, hasInitial: true, interrupt: 0x0200_0000),
            Port(base: 0x080, hasSaved: true, hasInitial: true, interrupt: 0x0040_0000),
            Port(base: 0x090, hasSaved: false, hasInitial: true, interrupt: 0x0100_0000),
            Port(base: 0x0C0, hasSaved: false, hasInitial: false, interrupt: 0x0020_0000),
            Port(base: 0x0D0, hasSaved: false, hasInitial: true, interrupt: 0x0010_0000),
            Port(base: 0x110, hasSaved: true, hasInitial: true, interrupt: 0x1000_0000),
            Port(base: 0x150, hasSaved: true, hasInitial: true, interrupt: 0x0800_0000),
            Port(base: 0x180, hasSaved: false, hasInitial: false, interrupt: 0x0000_0020),
            Port(base: 0x1C0, hasSaved: false, hasInitial: true, interrupt: 0x0004_0000),
            Port(base: 0x1D0, hasSaved: false, hasInitial: true, interrupt: 0x0008_0000),
        ]
    }

    /// CSR state bits as stored.
    struct State: OptionSet {
        let rawValue: UInt32
        static let enable = State(rawValue: 0x0100_0000)
        static let singleUpdate = State(rawValue: 0x0200_0000)
        static let complete = State(rawValue: 0x0800_0000)
        static let busException = State(rawValue: 0x1000_0000)
    }

    /// CSR command bits as written.
    private enum Command {
        static let setEnable: UInt32 = 0x0001_0000
        static let setSingleUpdate: UInt32 = 0x0002_0000
        static let setRead: UInt32 = 0x0004_0000
        static let clearComplete: UInt32 = 0x0008_0000
        static let reset: UInt32 = 0x0010_0000
        static func initBuffer(turbo: Bool) -> UInt32 { turbo ? 0x0080_0000 : 0x0020_0000 }
    }

    struct Channel {
        var state = State()
        // Inline storage: per-byte pointer updates need no heap array or uniqueness check.
        var saved = SIMD4<UInt32>()
        /// next, limit, start, stop
        var pointers = SIMD4<UInt32>()

        var next: UInt32 { get { pointers[0] } set { pointers[0] = newValue } }
        var limit: UInt32 { get { pointers[1] } set { pointers[1] = newValue } }
        var enabled: Bool { state.contains(.enable) }

        /// Load the second buffer (start/stop) into next/limit.
        mutating func chain() {
            next = pointers[2]
            limit = pointers[3]
            state.remove(.singleUpdate)
        }

        mutating func busFault() {
            state.remove(.enable)
            state.formUnion([.complete, .busException])
        }
    }

    var channels = [Channel](repeating: Channel(), count: 12)
    var scsi = SCSIBurst()
    /// 16-byte SCSI bursts per service: 1 on real hardware; 64 or 128 (a pretend 1024- or 2048-byte
    /// buffer) under the Super Charger.
    public var scsiBurstsPerService = 1
    private var soundOutSent = false
    private var sccToMemory = false
    private var optical = OpticalFIFO()

    public init() {}

    // MARK: Shared helpers

    /// RAM index of a DMA address, if it is inside main memory of `count` bytes.
    static func index(_ address: UInt32, span: Int = 1, in count: Int) -> Int? {
        guard address >= ramBase else { return nil }
        let i = Int(address - ramBase)
        return i + span <= count ? i : nil
    }

    /// The limit interrupt: complete when next reaches limit, chaining if a second buffer is
    /// queued; then raise the line whenever COMPLETE is set.
    mutating func reachLimit(_ c: Int, _ interrupts: inout UInt32) {
        if channels[c].next == channels[c].limit {
            channels[c].state.insert(.complete)
            if channels[c].state.contains(.singleUpdate) {
                channels[c].chain()
            } else {
                channels[c].state.remove(.enable)
            }
        }
        if channels[c].state.contains(.complete) { interrupts |= Port.table[c].interrupt }
    }

    // MARK: Registers

    public static func register(at address: UInt32) -> (channel: Int, register: Register)? {
        guard (0x0200_0000 ..< 0x0202_0000).contains(address), address & 3 == 0 else { return nil }
        let offset = (address - 0x0200_0000) & 0x1EFFF
        guard offset < decodeLimit else { return nil }
        let code = decodeTable[Int(offset >> 2)]
        let c = Int(code >> 4)
        switch code & 15 {
        case 0: return (c, .csr)
        case let k where k <= 4: return (c, .current(Int(k) - 1))
        case let k where k <= 8: return (c, .saved(Int(k) - 5))
        case 9: return (c, .initial)
        default: return nil
        }
    }

    /// Every register offset lies below this (the last initial-buffer register is $43D0).
    private static let decodeLimit: UInt32 = 0x4400

    /// One byte per long offset below `decodeLimit`: channel << 4 | kind, where kind 0 is the
    /// CSR, 1–4 current pointers, 5–8 saved pointers, 9 the initial buffer, and $F nothing.
    /// Built by searching the channel table in its order, so the first match wins as it would
    /// in a search; a register access then costs one load instead of a twelve-entry search.
    private static let decodeTable: [UInt8] = (0 ..< decodeLimit / 4).map { long in
        let offset = long * 4
        for (c, port) in Port.table.enumerated() {
            let pointerBase = 0x4000 + port.base
            let channel = UInt8(c) << 4
            if offset == port.base { return channel }
            if (pointerBase ..< pointerBase + 16).contains(offset) { return channel | UInt8(1 + (offset - pointerBase) / 4) }
            if port.hasSaved, (pointerBase - 16 ..< pointerBase).contains(offset) {
                return channel | UInt8(5 + (offset - (pointerBase - 16)) / 4)
            }
            if port.hasInitial, offset == 0x4200 + port.base { return channel | 9 }
        }
        return 0x0F
    }

    public func readLong(channel: Int, register: Register) -> UInt32 {
        let ch = channels[channel]
        switch register {
        case .csr: return ch.state.rawValue
        case let .saved(i): return ch.saved[i]
        case let .current(i): return ch.pointers[i]
        case .initial: return ch.next
        }
    }

    public mutating func writeLong(_ value: UInt32, channel: Int, register: Register, interrupts: inout UInt32) throws {
        switch register {
        case let .saved(i): channels[channel].saved[i] = value
        case let .current(i): channels[channel].pointers[i] = value
        case .initial:
            channels[channel].next = value
            if channel == Port.scsi { scsi.restart(offset: Int(value & 15)) }
        case .csr:
            try command(value, channel: channel, interrupts: &interrupts)
        }
    }

    private mutating func command(_ value: UInt32, channel c: Int, interrupts: inout UInt32) throws {
        let has = { (bit: UInt32) in value & bit != 0 }
        let initBuffer = has(Command.initBuffer(turbo: turbo))
        if c == Port.scsi {
            scsi.toMemory = has(Command.setRead)
            if initBuffer { scsi.restart(offset: 0) }
        } else if c == Port.scc {
            sccToMemory = has(Command.setRead)
        }

        var ch = channels[c]
        if has(Command.reset) { ch.state.subtract([.complete, .singleUpdate, .enable]) }
        if initBuffer, c == Port.optical { optical.clear() }
        if has(Command.setSingleUpdate) { ch.state.insert(.singleUpdate) }
        let memoryToMemory = !turbo && (c == Port.r2m || c == Port.m2r)
        if has(Command.setEnable) {
            ch.state.insert(.enable)
            if memoryToMemory, ch.next == ch.limit { ch.state.remove(.enable) }
        }
        if has(Command.clearComplete), turbo || ch.enabled { ch.state.remove(.complete) }
        channels[c] = ch

        if c == Port.ethernetTransmit || c == Port.ethernetReceive { ethernetStarted = true }
        if !ch.state.contains(.complete) { interrupts &= ~Port.table[c].interrupt }
        if has(Command.setEnable), memoryToMemory, channels[Port.r2m].enabled, channels[Port.m2r].enabled {
            throw Unsupported.memoryToMemory
        }
    }

    public mutating func reset() {
        for c in channels.indices { channels[c].state = [] }
        soundOutSent = false
        scsi.restart(offset: 0)
        scsi.toMemory = false
        sccToMemory = false
    }

    // MARK: Ethernet

    public var transmitBusException: Bool { channels[Port.ethernetTransmit].state.contains(.busException) }

    public var ethernetReceiveArmed: Bool {
        channels[Port.ethernetReceive].state.isSuperset(of: [.enable, .singleUpdate])
    }

    public var ethernetSavedLimit: UInt32 { channels[Port.ethernetReceive].saved[1] }

    private mutating func finishEthernet(_ c: Int, fault: Bool, _ interrupts: inout UInt32) {
        var ch = channels[c]
        ch.state.insert(.complete)
        if fault {
            ch.state.insert(.busException)
            ch.state.remove(.enable)
        } else if !ch.state.contains(.singleUpdate) {
            ch.state.remove(.enable)
        } else {
            ch.chain()
            if turbo { ch.saved[0] = ch.next }
        }
        channels[c] = ch
        interrupts |= Port.table[c].interrupt
    }

    public mutating func ethernetTransmit(into buffer: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool? {
        let c = Port.ethernetTransmit
        guard channels[c].enabled else { return nil }
        let address = channels[c].next
        let rawLimit = channels[c].limit
        let limit = rawLimit & 0x3FFF_FFFF
        if buffer.isEmpty { channels[c].saved[0] = address }
        let requested = limit < address ? 0 : Int(limit - address)
        let available = Self.index(address, span: 0, in: ram.count).map { ram.count - $0 } ?? 0
        let count = min(requested, available, max(0, 65_536 - buffer.count))
        if count > 0 {
            let start = Int(address - Self.ramBase)
            buffer += ram[start ..< start + count]
        }
        channels[c].next = address &+ UInt32(count)
        let fault = limit < address || count != requested
        finishEthernet(c, fault: fault, &interrupts)
        return !fault && rawLimit & 0x8000_0000 != 0
    }

    public mutating func ethernetReceive(_ packet: [UInt8], position: inout Int, endOfChain: Bool,
                                         ram: inout [UInt8], interrupts: inout UInt32) throws {
        let c = Port.ethernetReceive
        guard channels[c].enabled else { return }
        let address = channels[c].next
        let limit = channels[c].limit
        guard address & 15 == 0, limit & 15 == 0 else { throw Unsupported.unalignedEthernetReceive }
        let chainedAtEntry = channels[c].state.contains(.singleUpdate)
        if position == 0 { channels[c].saved[0] = address }
        let requested = limit < address ? 0 : min(Int(limit - address), packet.count - position)
        let available = Self.index(address, span: 0, in: ram.count).map { ram.count - $0 } ?? 0
        let count = min(requested, available)
        if count > 0 {
            let at = Int(address - Self.ramBase)
            ram.replaceSubrange(at ..< at + count, with: packet[position ..< position + count])
        }
        position += count
        let endpoint = address &+ UInt32(count)
        channels[c].next = endpoint
        let fault = limit < address || count != requested
        if !fault, position == packet.count {
            channels[c].saved[1] = endpoint
            if turbo {
                ethernetSavedNibble = UInt8(endpoint & 15)
                if !chainedAtEntry { channels[c].next = min(limit, (endpoint & ~15) &+ 16) }
            }
            if endOfChain { channels[c].next |= 0x4000_0000 }
        }
        finishEthernet(c, fault: fault, &interrupts)
    }

    // MARK: Optical

    /// The optical channel's 16-byte burst buffer.
    private struct OpticalFIFO {
        var bytes = [UInt8](repeating: 0, count: 16)
        var size = 0
        var limit = 0
        var full: Bool { limit >= 16 }
        mutating func clear() { (size, limit) = (0, 0) }
    }

    /// Checks shared by both optical directions; false when the channel is off.
    private func opticalReady() throws -> Bool {
        let ch = channels[Port.optical]
        guard ch.enabled else { return false }
        guard ch.limit & 15 == 0, ch.next & 3 == 0 else { throw Unsupported.unalignedOptical }
        return true
    }

    public mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws {
        guard try opticalReady() else { return }
        let c = Port.optical
        bursts: while channels[c].next < channels[c].limit {
            while !optical.full, channels[c].next < channels[c].limit {
                guard let at = Self.index(channels[c].next, span: 4, in: ram.count) else {
                    channels[c].busFault()
                    break bursts
                }
                optical.bytes.replaceSubrange(optical.limit ..< optical.limit + 4, with: ram[at ..< at + 4])
                channels[c].next += 4
                optical.limit += 4
                optical.size += 4
            }
            guard optical.full else { break }
            while optical.size > 0, buffer.size < buffer.limit {
                buffer.data[buffer.size] = optical.bytes[optical.limit - optical.size]
                buffer.size += 1
                optical.size -= 1
            }
            guard optical.size == 0 else { break }
            optical.limit = 0
        }
        reachLimit(c, &interrupts)
    }

    public mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard try opticalReady() else { return }
        let c = Port.optical
        bursts: while channels[c].next <= channels[c].limit {
            while !optical.full, buffer.size > 0 {
                optical.bytes[optical.limit] = buffer.data[buffer.limit - buffer.size]
                buffer.size -= 1
                optical.limit += 1
                optical.size += 1
            }
            guard optical.full else { break }
            while channels[c].next < channels[c].limit, optical.size > 0 {
                guard let at = Self.index(channels[c].next, span: 4, in: ram.count) else {
                    channels[c].busFault()
                    break bursts
                }
                let from = 16 - optical.size
                ram.replaceSubrange(at ..< at + 4, with: optical.bytes[from ..< from + 4])
                channels[c].next += 4
                optical.size -= 4
            }
            guard optical.size == 0 else { break }
            optical.limit = 0
        }
        reachLimit(c, &interrupts)
    }

    // MARK: Sound out

    public mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int> {
        let c = Port.soundOut
        if soundOutSent {
            soundOutSent = false
            if channels[c].enabled { reachLimit(c, &interrupts) }
        }
        guard channels[c].enabled else { return 0 ..< 0 }
        channels[c].next &= ~3
        channels[c].limit &= ~3
        let (next, limit) = (channels[c].next, channels[c].limit)
        guard next < limit else { return 0 ..< 0 }
        let count = min(Int(limit - next), 2048)
        guard let first = Self.index(next, span: count, in: ram.count) else {
            channels[c].busFault()
            return 0 ..< 0
        }
        channels[c].next += UInt32(count)
        soundOutSent = true
        return first ..< first + count
    }

    // MARK: DSP, SCC, video

    public var dspReady: Bool {
        let ch = channels[Port.dsp]
        return ch.enabled && ch.next < ch.limit
    }

    public mutating func dspByte(_ byte: UInt8, toMemory: Bool, ram: inout [UInt8],
                                 interrupts: inout UInt32) -> (byte: UInt8, blockEnd: Bool) {
        let c = Port.dsp
        // One read of the channel; it is written back only when it changes.
        let (next, limit) = (channels[c].next, channels[c].limit)
        guard channels[c].enabled, next < limit else { return (0, false) }
        guard let at = Self.index(next, in: ram.count) else {
            channels[c].busFault()
            return (0, false)
        }
        let value: UInt8
        if toMemory {
            ram[at] = byte
            value = 0
        } else {
            value = ram[at]
        }
        channels[c].next = next + 1
        let end = next + 1 == limit
        if end { reachLimit(c, &interrupts) }
        return (value, end)
    }

    public var sccTransmitReady: Bool {
        let ch = channels[Port.scc]
        return ch.enabled && !sccToMemory && ch.next < ch.limit
    }

    public mutating func sccTransmitByte(ram: [UInt8], interrupts: inout UInt32) -> UInt8? {
        let c = Port.scc
        guard sccTransmitReady else { return nil }
        guard let at = Self.index(channels[c].next, in: ram.count) else {
            channels[c].busFault()
            return nil
        }
        channels[c].next += 1
        reachLimit(c, &interrupts)
        return ram[at]
    }

    public mutating func videoRetrace(interrupts: inout UInt32) {
        let c = Port.video
        guard channels[c].limit == 0xEA else { return }
        channels[c].state.insert(.complete)
        interrupts |= Port.table[c].interrupt
    }
}
