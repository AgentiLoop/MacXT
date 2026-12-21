// The DMA controller of NeXT's boards: twelve channels, each a control and status register and a
// set of address registers, moving bytes between main memory and a device.
// No manual for the chip is held. Each rule is written from:
//   - NetBSD's next68k include/cpu.h: the address of each channel's CSR (NEXT_P_*_CSR) and the
//     bit of its interrupt (NEXT_I_*_DMA);
//   - NetBSD's dev/nextdmareg.h, which carries NeXT's nextdev/dma.h: the channel's registers
//     (struct dma_dev), the bits of the CSR, and that a buffer begins on a long and ends on a
//     quad longword;
//   - NeXT's kernel (NeXTSTEP 3.3, /sdmach, read with its own symbols): dma_init, dma_list,
//     dma_start, dma_abort and dma_intr, and the SCSI driver's flush after a read;
//   - NetBSD's dev/nextdma.c and dev/esp.c: the end-of-packet bit of the Ethernet transmit
//     limit, and the flush;
//   - the logged register traffic of the ROMs, NeXTSTEP 3.3 and OPENSTEP 4.2 on the four boards.
// CLEANROOM_SPEC.md says for each rule which of these it rests on; Part 4 has the measurements.

import Intel82077
import MB8795Ethernet
import NeXTKMS
import NeXTOpticalController

public struct DMAController: EthernetDMA, SoundOutputDMA, FloppyDMA, OpticalDMA {
    /// Where the module stops instead of guessing.
    public enum Unsupported: Error, CustomStringConvertible {
        /// Both memory channels enabled on a board with the older chip: a copy within memory.
        case memoryToMemory
        /// An Ethernet receive buffer that does not lie on 16-byte lines.
        case unalignedEthernetReceive
        /// A SCSI or floppy buffer that does not begin on a long or end on a quad longword.
        case unalignedSCSI
        public var description: String {
            switch self {
            case .memoryToMemory: return "DMA from memory to memory is not modelled"
            case .unalignedEthernetReceive: return "Ethernet receive DMA buffer not on 16-byte lines"
            case .unalignedSCSI: return "SCSI DMA buffer not beginning on a long and ending on 16 bytes"
            }
        }
    }

    /// The channels, by NetBSD's names. The raw value is the bit of the channel's interrupt in
    /// the interrupt status register; the video channel interrupts through the video bit.
    public enum Channel: Int, CaseIterable, Sendable {
        case ethernetTransmit = 28, ethernetReceive = 27, scsi = 26, disk = 25, printer = 24
        case soundOut = 23, soundIn = 22, scc = 21, dsp = 20, memoryToRegister = 19
        case registerToMemory = 18, video = 5

        public var interrupt: UInt32 { 1 << UInt32(rawValue) }

        /// The CSR's address less $02000000.
        public var csr: UInt32 {
            switch self {
            case .ethernetTransmit: return 0x110
            case .ethernetReceive: return 0x150
            case .scsi: return 0x010
            case .disk: return 0x050
            case .printer: return 0x090
            case .soundOut: return 0x040
            case .soundIn: return 0x080
            case .scc: return 0x0C0
            case .dsp: return 0x0D0
            case .memoryToRegister: return 0x1D0
            case .registerToMemory: return 0x1C0
            case .video: return 0x180
            }
        }

        fileprivate var slot: Int {
            switch self {
            case .ethernetTransmit: return 0
            case .ethernetReceive: return 1
            case .scsi: return 2
            case .disk: return 3
            case .printer: return 4
            case .soundOut: return 5
            case .soundIn: return 6
            case .scc: return 7
            case .dsp: return 8
            case .memoryToRegister: return 9
            case .registerToMemory: return 10
            case .video: return 11
            }
        }
    }

    /// The address registers of a channel, in the order of struct dma_dev.
    public enum Pointer: Int, Sendable { case next, limit, start, stop }

    /// A register of a channel: the CSR, an address register, its saved copy, or the next
    /// register that also sets up the channel's buffer (dd_next_initbuf).
    public enum Register: Equatable, Sendable {
        case csr
        case current(Pointer)
        case saved(Pointer)
        case nextInitbuf
    }

    /// The CSR as read (nextdmareg.h).
    enum State {
        static let enable: UInt32 = 0x0100_0000
        static let singleUpdate: UInt32 = 0x0200_0000
        static let read: UInt32 = 0x0400_0000
        static let complete: UInt32 = 0x0800_0000
        static let busException: UInt32 = 0x1000_0000
    }

    /// The CSR as written (nextdmareg.h).
    enum Command {
        static let setEnable: UInt32 = 0x0001_0000
        static let setSingleUpdate: UInt32 = 0x0002_0000
        static let setRead: UInt32 = 0x0004_0000
        static let clearComplete: UInt32 = 0x0008_0000
        static let reset: UInt32 = 0x0010_0000
        static let initbuf: UInt32 = 0x0020_0000
        static let initbufTurbo: UInt32 = 0x0080_0000
    }

    /// The end-of-packet bit of the Ethernet transmit limit (nextdma.c).
    static let endOfPacket: UInt32 = 0x8000_0000

    public static let ramBase: UInt32 = 0x0400_0000
    /// The turbo boards' chip: its INITBUF command bit, and the SCSI flush.
    public var turbo = false
    /// A CSR of an Ethernet channel was written since the machine last looked.
    public var ethernetStarted = false
    /// Counts the transfers that wrote main memory (wrapping): a change tells the bus that
    /// RAM changed behind the CPU's back.
    public private(set) var memoryStores = 0
    private var storedLow = Int.max, storedHigh = 0

    private struct Registers {
        var csr: UInt32 = 0
        var current: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        var saved: (UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0)
        var next: UInt32 {
            get { current.0 }
            set { current.0 = newValue }
        }
        var limit: UInt32 {
            get { current.1 }
            set { current.1 = newValue }
        }
        var enabled: Bool { csr & State.enable != 0 }
        var toMemory: Bool { csr & State.read != 0 }
        subscript(pointer: Pointer) -> UInt32 {
            get {
                switch pointer {
                case .next: return current.0
                case .limit: return current.1
                case .start: return current.2
                case .stop: return current.3
                }
            }
            set {
                switch pointer {
                case .next: current.0 = newValue
                case .limit: current.1 = newValue
                case .start: current.2 = newValue
                case .stop: current.3 = newValue
                }
            }
        }
        subscript(saved pointer: Pointer) -> UInt32 {
            get {
                switch pointer {
                case .next: return saved.0
                case .limit: return saved.1
                case .start: return saved.2
                case .stop: return saved.3
                }
            }
            set {
                switch pointer {
                case .next: saved.0 = newValue
                case .limit: saved.1 = newValue
                case .start: saved.2 = newValue
                case .stop: saved.3 = newValue
                }
            }
        }
    }

    private var registers = [Registers](repeating: Registers(), count: Channel.allCases.count)
    /// The SCSI channel's quad longword between the device and memory; the floppy uses it too.
    var line = Line()

    public init() {}

    private subscript(channel: Channel) -> Registers {
        get { registers[channel.slot] }
        set { registers[channel.slot] = newValue }
    }

    // MARK: Registers

    /// The channel and register at a device address. The CSRs lie at the offsets cpu.h gives;
    /// the address registers of the channel whose CSR is at offset c lie at $4000 + c (next,
    /// limit, start, stop), their saved copies in the 16 bytes before, and the next register
    /// that sets up the buffer at $4200 + c (struct dma_dev). Where the saved copies of one
    /// channel would lie on the address registers of the channel 16 bytes below it, the
    /// address registers answer.
    public static func register(at address: UInt32) -> (channel: Channel, register: Register)? {
        guard address & 3 == 0, address >= 0x0200_0000 else { return nil }
        let offset = address - 0x0200_0000
        switch offset {
        case 0..<0x200:
            return channel(at: offset).map { ($0, .csr) }
        case 0x4000..<0x4200:
            if let owner = channel(at: offset & ~15) {
                return (owner, .current(Pointer(rawValue: Int(offset & 15) / 4)!))
            }
            if let owner = channel(at: (offset & ~15) + 16) {
                return (owner, .saved(Pointer(rawValue: Int(offset & 15) / 4)!))
            }
            return nil
        case 0x4200..<0x4400:
            return channel(at: offset - 0x4200).map { ($0, .nextInitbuf) }
        default:
            return nil
        }
    }

    /// The channel whose CSR is at this offset from $02000000 (or $4000 / $4200 less).
    private static func channel(at offset: UInt32) -> Channel? {
        switch offset & 0x3FFF {
        case 0x110: return .ethernetTransmit
        case 0x150: return .ethernetReceive
        case 0x010: return .scsi
        case 0x050: return .disk
        case 0x090: return .printer
        case 0x040: return .soundOut
        case 0x080: return .soundIn
        case 0x0C0: return .scc
        case 0x0D0: return .dsp
        case 0x1D0: return .memoryToRegister
        case 0x1C0: return .registerToMemory
        case 0x180: return .video
        default: return nil
        }
    }

    public func longRead(channel: Channel, register: Register) -> UInt32 {
        switch register {
        case .csr: return self[channel].csr
        case let .current(pointer): return self[channel][pointer]
        case let .saved(pointer): return self[channel][saved: pointer]
        case .nextInitbuf: return self[channel].next
        }
    }

    public mutating func writeLong(_ value: UInt32, channel: Channel, register: Register, interrupts: inout UInt32) throws {
        switch register {
        case let .current(pointer): self[channel][pointer] = value
        case let .saved(pointer): self[channel][saved: pointer] = value
        case .nextInitbuf:
            self[channel].next = value
            if channel == .scsi { line.empty() }
        case .csr:
            try command(value, channel: channel, interrupts: &interrupts)
        }
    }

    /// A write of the CSR. Each command bit does what nextdmareg.h names; the direction is
    /// set by every write (SETWRITE is no bit).
    private mutating func command(_ value: UInt32, channel: Channel, interrupts: inout UInt32) throws {
        var csr = self[channel].csr
        if value & Command.reset != 0 { csr &= ~(State.complete | State.singleUpdate | State.enable | State.busException) }
        if value & Command.setSingleUpdate != 0 { csr |= State.singleUpdate }
        if value & Command.setEnable != 0 { csr |= State.enable }
        // "clear complete conditional": only on a channel that runs (or is started by the same
        // write). NeXT's dma_intr looks for a channel found stopped with COMPLETE still set
        // after it wrote CLRCOMPLETE.
        if value & Command.clearComplete != 0 && csr & State.enable != 0 { csr &= ~State.complete }
        csr = value & Command.setRead != 0 ? csr | State.read : csr & ~State.read
        self[channel].csr = csr
        if channel == .scsi, value & (turbo ? Command.initbufTurbo : Command.initbuf) != 0 { line.empty() }
        if channel == .ethernetTransmit || channel == .ethernetReceive { ethernetStarted = true }
        signal(channel, &interrupts)
        if !turbo, value & Command.setEnable != 0, self[.memoryToRegister].enabled, self[.registerToMemory].enabled {
            throw Unsupported.memoryToMemory
        }
    }

    /// The channel's interrupt follows its COMPLETE bit.
    private func signal(_ channel: Channel, _ interrupts: inout UInt32) {
        if self[channel].csr & State.complete != 0 { interrupts |= channel.interrupt } else { interrupts &= ~channel.interrupt }
    }

    /// All CSRs cleared, the address registers kept.
    public mutating func reset() {
        for index in registers.indices { registers[index].csr = 0 }
        line.empty()
    }

    // MARK: Moving

    /// The channel has reached its limit: it completes, and either goes on with start and
    /// stop (single update set) or stops. NeXT's dma_intr finds a channel that went on
    /// complete and still enabled, and one that stopped complete and disabled.
    private mutating func reachedLimit(_ channel: Channel, _ interrupts: inout UInt32) {
        if self[channel].next == self[channel].limit { bufferDone(channel, &interrupts) }
    }

    /// The channel is done with its buffer: COMPLETE, then start and stop or a stop.
    private mutating func bufferDone(_ channel: Channel, _ interrupts: inout UInt32) {
        var registers = self[channel]
        registers.csr |= State.complete
        if registers.csr & State.singleUpdate != 0 {
            registers.next = registers.current.2
            registers.limit = registers.current.3
            registers.csr &= ~State.singleUpdate
        } else {
            registers.csr &= ~State.enable
        }
        self[channel] = registers
        signal(channel, &interrupts)
    }

    /// An address outside main memory: the channel stops with BUSEXC and COMPLETE.
    private mutating func busException(_ channel: Channel, _ interrupts: inout UInt32) {
        self[channel].csr = (self[channel].csr & ~State.enable) | State.complete | State.busException
        signal(channel, &interrupts)
    }

    /// Nil keeps flat RAM. A configured board supplies its full bank-window backing array.
    public var ramBanks: RAMBanks?

    /// The offset of a complete transfer within the decoded address window.
    private func memory(_ address: UInt32, _ count: Int, in ram: Int) -> Int? {
        guard address >= Self.ramBase else { return nil }
        let start = Int(address - Self.ramBase)
        let capacity = min(ram, ramBanks?.addressBytes ?? ram)
        return start <= capacity && count <= capacity - start ? start : nil
    }

    private func readMemory(_ offset: Int, ram: [UInt8]) -> UInt8 {
        guard let banks = ramBanks else { return ram[offset] }
        guard let index = banks.index(offset: offset) else {
            return RAMBanks.emptyByte(at: Self.ramBase + UInt32(offset))
        }
        return ram[index]
    }

    private mutating func writeMemory(_ value: UInt8, offset: Int, ram: inout [UInt8]) {
        let index: Int
        if let banks = ramBanks {
            guard let mapped = banks.index(offset: offset) else { return }
            index = mapped
        } else { index = offset }
        ram[index] = value
        stored(at: index, count: 1)
    }

    private func readMemory(_ range: Range<Int>, ram: [UInt8]) -> [UInt8] {
        if ramBanks?.isFull != false { return Array(ram[range]) }
        return range.map { readMemory($0, ram: ram) }
    }

    private mutating func storeMemory(_ bytes: ArraySlice<UInt8>, offset: Int, ram: inout [UInt8]) {
        if ramBanks?.isFull != false {
            ram.replaceSubrange(offset..<(offset + bytes.count), with: bytes)
            stored(at: offset, count: bytes.count)
        } else {
            for (index, byte) in bytes.enumerated() {
                writeMemory(byte, offset: offset + index, ram: &ram)
            }
        }
    }

    private mutating func stored(at offset: Int, count: Int) {
        memoryStores &+= 1
        storedLow = min(storedLow, offset)
        storedHigh = max(storedHigh, offset + count)
    }

    /// What was written to RAM since the last time this was asked, as one span of offsets
    /// (the least and the most address any store reached), and forgets it.
    public mutating func takeStoredSpan() -> Range<Int>? {
        defer { storedLow = Int.max; storedHigh = 0 }
        return storedLow < storedHigh ? storedLow..<storedHigh : nil
    }

    // MARK: SCSI and floppy

    /// NeXT's rule for the channel's buffers: begin on a long, end on a quad longword.
    private func checkAlignment() throws {
        let scsi = self[.scsi]
        guard scsi.next & 3 == 0, scsi.limit & 15 == 0 else { throw Unsupported.unalignedSCSI }
    }

    /// The bytes from next to the end of its quad longword (or the limit, if nearer).
    private var lineRoom: Int {
        let scsi = self[.scsi]
        return min(16 - Int(scsi.next & 15), Int(scsi.limit &- scsi.next))
    }

    /// Writes the line's bytes at next. False (and a bus exception) if it is not main memory.
    private mutating func storeLine(_ count: Int, ram: inout [UInt8], interrupts: inout UInt32) -> Bool {
        guard let offset = memory(self[.scsi].next, count, in: ram.count) else {
            busException(.scsi, &interrupts)
            return false
        }
        if ramBanks?.isFull != false {
            line.take(count, into: &ram, at: offset)
            stored(at: offset, count: count)
        } else {
            for index in 0..<count {
                writeMemory(line.first!, offset: offset + index, ram: &ram)
                line.dropFirst()
            }
        }
        self[.scsi].next += UInt32(count)
        return true
    }

    /// Reads the next line from memory into the buffer. False (and a bus exception) if it is not
    /// main memory.
    private mutating func loadLine(ram: [UInt8], interrupts: inout UInt32) -> Bool {
        let count = lineRoom
        guard let offset = memory(self[.scsi].next, count, in: ram.count) else {
            busException(.scsi, &interrupts)
            return false
        }
        if ramBanks?.isFull != false {
            line.fill(from: ram[offset..<(offset + count)])
        } else {
            line.fill(from: readMemory(offset..<(offset + count), ram: ram)[...])
        }
        self[.scsi].next += UInt32(count)
        return true
    }

    /// One service of the channel going to memory: it takes the device's bytes until its
    /// line is full and then writes the line. True if a line was written.
    public mutating func scsiReceive(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard self[.scsi].enabled && self[.scsi].toMemory else { return false }
        try checkAlignment()
        defer { reachedLimit(.scsi, &interrupts) }
        let room = lineRoom
        guard room > 0 else { return false }
        while line.count < room, let byte = nextByte() { line.append(byte) }
        return line.count == room && storeLine(room, ram: &ram, interrupts: &interrupts)
    }

    /// One service of the channel coming from memory: with its line given out it reads the next
    /// one, and hands the device bytes for as long as the device takes them. True if a line was
    /// read.
    public mutating func scsiSend(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard self[.scsi].enabled else { return false }
        try checkAlignment()
        defer { reachedLimit(.scsi, &interrupts) }
        var loaded = false
        if line.isEmpty, self[.scsi].next != self[.scsi].limit {
            guard loadLine(ram: ram, interrupts: &interrupts) else { return false }
            loaded = true
        }
        while let byte = line.first, accept(byte) { line.dropFirst() }
        return loaded
    }

    /// Nothing for the channel to do until the device or the guest acts.
    public var scsiIdle: Bool { mutating get {
        let scsi = self[.scsi]
        return !scsi.enabled || (line.isEmpty && scsi.csr & State.complete == 0 && scsi.next != scsi.limit
                                 && scsi.next & 3 == 0 && scsi.limit & 15 == 0)
    } }

    /// The SCSI chip's flush going to memory. The older chip writes one long of its line, zeros
    /// where it holds no bytes; the turbo boards' chip writes the rest of the line. NeXT's SCSI
    /// driver flushes eight times after a read on the older chip, once on the turbo boards.
    public mutating func scsiFlush(ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard self[.scsi].enabled && self[.scsi].toMemory else { return }
        if !turbo { try checkAlignment() }
        let room = lineRoom
        guard room > 0 else { return }
        let count = turbo ? room : min(4, room)
        line.pad(to: count)
        guard storeLine(count, ram: &ram, interrupts: &interrupts) else { return }
        reachedLimit(.scsi, &interrupts)
    }

    /// The floppy controller's bytes into memory through the SCSI channel: whole lines while
    /// there are bytes and room; a line not yet full waits for more.
    public mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws {
        guard self[.scsi].enabled else { return }
        try checkAlignment()
        while lineRoom > 0 {
            let room = lineRoom
            while line.count < room, let byte = nextByte() { line.append(byte) }
            guard line.count == room, storeLine(room, ram: &ram, interrupts: &interrupts) else { break }
        }
        reachedLimit(.scsi, &interrupts)
    }

    /// Memory to the floppy controller through the SCSI channel: line after line while the
    /// controller takes the bytes. A line already read is given out even after the channel
    /// stopped.
    public mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {
        guard self[.scsi].enabled || !line.isEmpty else { return }
        try checkAlignment()
        while true {
            if line.isEmpty {
                guard self[.scsi].enabled, lineRoom > 0, loadLine(ram: ram, interrupts: &interrupts) else { break }
            }
            while let byte = line.first, accept(byte) { line.dropFirst() }
            guard line.isEmpty else { break }
        }
        reachedLimit(.scsi, &interrupts)
    }

    // MARK: Ethernet

    public var txFault: Bool { self[.ethernetTransmit].csr & State.busException != 0 }
    public var rxFault: Bool { self[.ethernetReceive].csr & State.busException != 0 }
    /// The receive channel is enabled with a buffer to go on with.
    public var rxArmed: Bool { self[.ethernetReceive].csr & (State.enable | State.singleUpdate) == State.enable | State.singleUpdate }
    /// Where the last whole frame received ended.
    public var rxLimit: UInt32 { self[.ethernetReceive][saved: .limit] }

    /// The transmit channel's buffer, next to its limit less the end-of-packet bit, appended to
    /// the bytes of the frame. Nil if the channel is not enabled; else whether the buffer ended
    /// the frame (its limit had the end-of-packet bit).
    public mutating func ethernetTransmit(into buffer: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool? {
        let registers = self[.ethernetTransmit]
        guard registers.enabled else { return nil }
        let end = registers.limit & ~Self.endOfPacket
        // A limit before next is taken for a bus exception [assumed: no guest gives one].
        guard end >= registers.next, let offset = memory(registers.next, Int(end - registers.next), in: ram.count) else {
            busException(.ethernetTransmit, &interrupts)
            return false
        }
        if ramBanks?.isFull != false {
            buffer.append(contentsOf: ram[offset..<(offset + Int(end - registers.next))])
        } else {
            buffer.append(contentsOf: readMemory(offset..<(offset + Int(end - registers.next)), ram: ram))
        }
        self[.ethernetTransmit].next = end
        bufferDone(.ethernetTransmit, &interrupts)
        return registers.limit & Self.endOfPacket != 0
    }

    /// Moves what the channel has room for of a received frame into memory. When the whole frame
    /// is in, the saved-limit register holds the address after its last byte: that is where NeXT's
    /// drivers were seen to read a frame's length (CLEANROOM_SPEC.md, "Ethernet receive: evidence").
    public mutating func ethernetReceive(_ packet: [UInt8], position: inout Int, ram: inout [UInt8], interrupts: inout UInt32) throws {
        let registers = self[.ethernetReceive]
        guard registers.enabled else { return }
        guard (registers.next | registers.limit) & 15 == 0 else { throw Unsupported.unalignedEthernetReceive }
        let count = min(registers.limit >= registers.next ? Int(registers.limit - registers.next) : 0, packet.count - position)
        guard registers.limit >= registers.next, let offset = memory(registers.next, count, in: ram.count) else {
            busException(.ethernetReceive, &interrupts)
            return
        }
        storeMemory(packet[position..<(position + count)], offset: offset, ram: &ram)
        position += count
        let end = registers.next + UInt32(count)
        if position == packet.count { self[.ethernetReceive][saved: .limit] = end }
        self[.ethernetReceive].next = end
        bufferDone(.ethernetReceive, &interrupts)
    }

    // MARK: Sound, DSP, SCC, video, optical

    /// The sound out channel's buffer for the sound interface, in whole frames of 16-bit stereo
    /// (longs). The buffer handed over last time completes when the next one is asked for.
    public mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int> {
        if soundOutGiven {
            soundOutGiven = false
            if self[.soundOut].enabled { reachedLimit(.soundOut, &interrupts) }
        }
        let registers = self[.soundOut]
        guard registers.enabled else { return 0..<0 }
        let start = registers.next & ~3, end = registers.limit & ~3
        guard start < end else { return 0..<0 }
        guard let offset = memory(start, Int(end - start), in: ram.count) else {
            busException(.soundOut, &interrupts)
            return 0..<0
        }
        self[.soundOut].next = end
        self[.soundOut].limit = end
        soundOutGiven = true
        return offset..<(offset + Int(end - start))
    }
    private var soundOutGiven = false

    /// Resolve the address-window offsets returned by soundOut through the fitted banks.
    public func soundBytes(in range: Range<Int>, ram: [UInt8]) -> [UInt8] {
        readMemory(range, ram: ram)
    }

    public var dspReady: Bool { mutating get { self[.dsp].enabled && self[.dsp].next < self[.dsp].limit } }

    /// One byte between the DSP and memory. Answers the byte read (0 going to memory) and
    /// whether it was the buffer's last.
    public mutating func dspByte(_ byte: UInt8, toMemory: Bool, ram: inout [UInt8], interrupts: inout UInt32) -> (byte: UInt8, blockEnd: Bool) {
        guard dspReady else { return (0, false) }
        guard let offset = memory(self[.dsp].next, 1, in: ram.count) else {
            busException(.dsp, &interrupts)
            return (0, false)
        }
        var answer: UInt8 = 0
        if toMemory {
            writeMemory(byte, offset: offset, ram: &ram)
        } else {
            answer = readMemory(offset, ram: ram)
        }
        self[.dsp].next += 1
        let last = self[.dsp].next == self[.dsp].limit
        reachedLimit(.dsp, &interrupts)
        return (answer, last)
    }

    public var sccTransmitReady: Bool { mutating get {
        let scc = self[.scc]
        return scc.enabled && !scc.toMemory && scc.next < scc.limit
    } }

    /// The next byte of the SCC channel's buffer for the serial chip.
    public mutating func sccTransmitByte(ram: [UInt8], interrupts: inout UInt32) -> UInt8? {
        guard sccTransmitReady else { return nil }
        guard let offset = memory(self[.scc].next, 1, in: ram.count) else {
            busException(.scc, &interrupts)
            return nil
        }
        self[.scc].next += 1
        reachedLimit(.scc, &interrupts)
        return readMemory(offset, ram: ram)
    }

    /// A vertical retrace: once the guest has given the video channel a limit, it completes and
    /// interrupts (CLEANROOM_SPEC.md, 3.12).
    public mutating func videoRetrace(interrupts: inout UInt32) {
        guard self[.video].limit != 0 else { return }
        self[.video].csr |= State.complete
        signal(.video, &interrupts)
    }

    /// The optical channel hands the storage processor up to `count` bytes of main memory.
    /// What the channel is seen to do for it is in NeXTOpticalController's CLEANROOM_SPEC.md,
    /// "Evidence".
    public mutating func opticalBytes(_ count: Int, ram: [UInt8], interrupts: inout UInt32) -> [UInt8] {
        guard let span = opticalSpan(count, capacity: ram.count, interrupts: &interrupts) else { return [] }
        return readMemory(span, ram: ram)
    }

    /// The optical channel takes bytes of the storage processor's into main memory.
    public mutating func opticalStore(_ bytes: ArraySlice<UInt8>, ram: inout [UInt8], interrupts: inout UInt32) -> Int {
        guard let span = opticalSpan(bytes.count, capacity: ram.count, interrupts: &interrupts) else { return 0 }
        storeMemory(bytes.prefix(span.count), offset: span.lowerBound, ram: &ram)
        return span.count
    }

    /// The next bytes of main memory the optical channel is at, `count` of them at most, and
    /// the channel moved past them; nil when it is not enabled or has none left.
    private mutating func opticalSpan(_ count: Int, capacity: Int, interrupts: inout UInt32) -> Range<Int>? {
        let disk = self[.disk]
        guard disk.enabled, disk.next < disk.limit, count > 0 else { return nil }
        let length = min(count, Int(disk.limit - disk.next))
        guard let offset = memory(disk.next, length, in: capacity) else {
            busException(.disk, &interrupts)
            return nil
        }
        self[.disk].next += UInt32(length)
        reachedLimit(.disk, &interrupts)
        return offset..<(offset + length)
    }
}
