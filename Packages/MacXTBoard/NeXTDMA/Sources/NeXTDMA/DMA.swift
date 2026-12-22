// The DMA controller of NeXT's boards: twelve channels, each a control and status register and a
// set of address registers, moving bytes between main memory and a device.
//
// This file is the controller as the guest sees it: which channels there are, where their
// registers lie, and what reading and writing them does. Transfers.swift moves the bytes.
// ControlStatus.swift is the CSR, ChannelState.swift a channel's registers, Quadword.swift the
// SCSI channel's line, MemoryPort.swift main memory and RAMBanks.swift the banks behind it.
//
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

public struct DMAController {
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

        /// The channel's place among the states: the order they are declared in.
        @inline(__always) fileprivate var place: Int {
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

        /// The channels by CSR address, one entry for each 16 bytes.
        private static let byAddress: [Channel?] = {
            var table = [Channel?](repeating: nil, count: 0x20)
            for channel in allCases { table[Int(channel.csr >> 4)] = channel }
            return table
        }()

        /// The channel whose CSR is this far from the first; nil if there is none.
        fileprivate init?(csr offset: UInt32) {
            guard offset & 15 == 0, offset < 0x200, let channel = Self.byAddress[Int(offset >> 4)] else { return nil }
            self = channel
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

    public static let ramBase: UInt32 = 0x0400_0000
    /// The turbo boards' chip: its INITBUF command bit, and the SCSI flush.
    public var turbo = false
    /// A CSR of an Ethernet channel was written since the machine last looked.
    public var ethernetStarted = false

    private var states = [ChannelState](repeating: ChannelState(), count: Channel.allCases.count)
    /// The SCSI channel's quad longword between the device and memory; the floppy uses it too.
    var line = Quadword()
    var memory = MemoryPort()
    /// The sound interface has the sound out channel's buffer and has not asked for another.
    var soundIsPlaying = false

    public init() {}

    /// A channel's state, changed in place.
    subscript(channel: Channel) -> ChannelState {
        @inline(__always) get { states[channel.place] }
        @inline(__always) _modify { yield &states[channel.place] }
    }

    // MARK: Main memory

    /// Nil keeps flat RAM. A configured board supplies its full bank-window backing array.
    public var ramBanks: RAMBanks? {
        get { memory.banks }
        set { memory.banks = newValue }
    }

    /// Counts the transfers that wrote main memory (wrapping): a change tells the bus that
    /// RAM changed behind the CPU's back.
    public var memoryStores: Int { memory.stores }

    /// What was written to RAM since the last time this was asked, as one span of offsets
    /// (the least and the most address any store reached), and forgets it.
    public mutating func takeStoredSpan() -> Range<Int>? { memory.takeWritten() }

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
            return Channel(csr: offset).map { ($0, .csr) }
        case 0x4000..<0x4200:
            let row = offset & 0x1F0
            guard let pointer = Pointer(rawValue: Int(offset & 15) / 4) else { return nil }
            if let owner = Channel(csr: row) { return (owner, .current(pointer)) }
            return Channel(csr: row + 16).map { ($0, .saved(pointer)) }
        case 0x4200..<0x4400:
            return Channel(csr: offset - 0x4200).map { ($0, .nextInitbuf) }
        default:
            return nil
        }
    }

    public func longRead(channel: Channel, register: Register) -> UInt32 {
        self[channel].value(of: register)
    }

    public mutating func writeLong(_ value: UInt32, channel: Channel, register: Register, interrupts: inout UInt32) throws {
        switch register {
        case let .current(pointer): self[channel].point(pointer, at: value)
        case let .saved(pointer): self[channel].save(pointer, value)
        case .nextInitbuf:
            self[channel].leg.next = value
            if channel == .scsi { line.empty() }
        case .csr:
            try order(Orders(rawValue: value), channel, &interrupts)
        }
    }

    private mutating func order(_ orders: Orders, _ channel: Channel, _ interrupts: inout UInt32) throws {
        update(channel, &interrupts) { $0.status.obey(orders) }
        switch channel {
        case .scsi: if orders.contains(.emptyLine(turbo: turbo)) { line.empty() }
        case .ethernetTransmit, .ethernetReceive: ethernetStarted = true
        default: break
        }
        if !turbo, orders.contains(.enable), self[.memoryToRegister].isEnabled, self[.registerToMemory].isEnabled {
            throw Unsupported.memoryToMemory
        }
    }

    /// All CSRs cleared, the address registers kept.
    public mutating func reset() {
        for place in states.indices { states[place].status = [] }
        line.empty()
    }

    /// Every change of a channel's condition goes through here, so that its interrupt always
    /// follows its COMPLETE bit.
    @inline(__always) mutating func update(_ channel: Channel, _ interrupts: inout UInt32, _ change: (inout ChannelState) -> Void) {
        change(&self[channel])
        if self[channel].status.contains(.complete) {
            interrupts |= channel.interrupt
        } else {
            interrupts &= ~channel.interrupt
        }
    }
}
