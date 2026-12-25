// The Ethernet controller of a NeXT board: Fujitsu's MB8795B on the NeXTcube and NeXTstation
// Color, and the controller of the turbo boards, which answers at the same registers.
//
// This file is the chip: its registers, where its frames go, and what it does when the guest starts
// a transfer or a frame's time on the wire is over. StatusPin.swift is a status register with its
// mask and interrupt, AddressMatch.swift which frames are taken, FrameCheck.swift the bytes that
// end one, and WireTime.swift how long a frame is on the wire.
//
// Manual: Fujitsu MB8795B Ethernet Data Link Controller data sheet (in Fujitsu's 1987 data
//   book of 8/16-bit microprocessors and peripherals, from page 5-22): the sixteen
//   registers, which status bits a written 1 clears, the mask registers and the two interrupt
//   pins, the four address match modes and the address size bit, the reset register, the
//   loopback control bit, net busy and "transmitted packet was received".
//   NetBSD's next68k driver (dev/mb8795reg.h, mb8795.c, if_xe.c, nextdma.c): the frame's four
//   CRC bytes are handed to the host; on the boards that are not turbo the transmit channel's
//   limit lies 15 bytes behind the frame and carries an end-of-packet flag; on the turbo
//   boards the transmit mode's bit 7 starts a transmission and the receive mode keeps the
//   match modes in its bits 1-0.
//   NEXTSTEP 3.3's kernel, by the names of its symbol table: `_encontrol` and `_eninit` for the
//   turbo controller's receive modes, `_dma_intr` and `_en_recv` for its register 7.
//   The network start code of the Rev 3.3 v74 ROM (from $01008E5E), which has one branch
//   for the boards that are not turbo and one for the others: where the two controllers
//   differ, it shows how.
// When things happen is MacXT2's way (its EthernetController and NeXTMotherboard+DMA): a frame
//   is sent the moment the guest starts it, a frame from the network reaches the receiver when
//   the wire has carried it, and the wire waits for a driver that has not answered for the frame
//   before. There is no round the chip makes by the clock.
// The rest is what the ROMs and the kernels were measured to need: this module's
//   CLEANROOM_SPEC.md, Part 4.

public protocol EthernetDMA {
    /// The receive channel went on into its next buffer and its driver has not answered the
    /// interrupt for the buffer before: where that frame ended is still for it to read.
    var receiveChannelAwaitsItsDriver: Bool { get }
    var txFault: Bool { get }
    var rxFault: Bool { get }
    /// The address after the last byte of the last whole frame the receive channel took.
    var rxLimit: UInt32 { get }
    mutating func ethernetReceive(_ bytes: [UInt8], position: inout Int, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func ethernetTransmit(into bytes: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool?
}

public extension EthernetDMA {
    var rxFault: Bool { false }
    var rxLimit: UInt32 { 0 }
}

public protocol NetworkAttachment: AnyObject, Sendable {
    func transmit(_ frame: [UInt8])
    func receive() -> [UInt8]?
    /// Has `call` called, on any thread, when there is a frame to receive. Whoever runs the machine need
    /// not go and look then.
    func whenFramesArrive(_ call: @escaping @Sendable () -> Void)
}

public extension NetworkAttachment {
    func whenFramesArrive(_ call: @escaping @Sendable () -> Void) {}
}

public struct Ethernet {
    /// Where a frame the transmitter sends goes: nowhere, back to the chip's own receiver, or to
    /// the network that is attached. A thin wire with nothing on it is not even that: without its
    /// terminators it throws every signal back, and the chip hears itself collide.
    public enum Link { case nothingAttached, openThinWire, loopback, network }
    public static let speeds = [10, 100, 1000, 2500]
    public static let rxIRQ: UInt32 = 0x0000_0200
    public static let txIRQ: UInt32 = 0x0000_0400

    public var network: (any NetworkAttachment)?
    public private(set) var framesSent = 0
    public var turbo = false
    public var megabitsPerSecond: Int {
        get { wire.megabitsPerSecond }
        set { wire.megabitsPerSecond = newValue }
    }
    /// A mode register was written: the guest may have started a transmission, or let frames in.
    public var modeWritten = false

    /// Bits of the transmit status register (data sheet, address 00H).
    private enum Transmit {
        static let ready: UInt8 = 0x80, netBusy: UInt8 = 0x40, received: UInt8 = 0x20, shorted: UInt8 = 0x10
        static let underflow: UInt8 = 0x08, sixteenCollisions: UInt8 = 0x02
    }
    /// Bits of the receive status register (address 02H).
    private enum Receive {
        static let packetOK: UInt8 = 0x80, overflow: UInt8 = 0x01
    }
    /// Bits of the transmit mode register (address 04H); all but loopback are the turbo boards'.
    private enum Mode {
        static let start: UInt8 = 0x80, twistedPair: UInt8 = 0x04, loopback: UInt8 = 0x02
    }

    // What a written 1 clears, and which mask bits exist (6 and 4, 6 and 5 are "no bit, read as 0").
    private var transmitter = StatusPin(status: Transmit.ready, clearable: 0x0F, maskable: 0xAF)
    private var receiver = StatusPin(clearable: 0x8F, maskable: 0x9F)
    private var transmitMode: UInt8 = 0
    private var match = AddressMatch()
    /// The reset register's latch: the controller does nothing while it is set.
    private var isHeld = true
    /// The turbo boards' register 7: the lowest four bits of the address at which the last frame
    /// received ended. NEXTSTEP's kernel adds them to the receive channel's next address, less
    /// sixteen, when that channel has stopped (`_dma_intr`, $0407CB42; `_en_recv`, $0409BBCA).
    private var lowFourBitsOfWhereTheLastFrameEnded: UInt8 = 0

    /// The frame being sent, as far as the DMA channel has handed it over.
    private var outgoing: [UInt8] = []
    /// The frame at the receiver, and how much of it the DMA channel has taken.
    private var incoming: (frame: [UInt8], taken: Int)?
    /// The network's next frame, and the microsecond at which the wire has carried it here.
    private var onTheWire: (frame: [UInt8], arrives: UInt64)?
    /// When the frame before it got here; nil if none ever did.
    private var lastArrival: UInt64?
    private var wire = WireTime()

    public init() {}

    // MARK: Registers

    /// The register a device address selects: sixteen bytes at $02006000 (NetBSD: NEXT_P_ENET).
    public static func register(_ address: UInt32) -> UInt32? {
        let offset = address &- 0x0200_6000
        return offset < 16 ? offset : nil
    }

    /// The byte at an address `register(_:)` answered for; nil if the controller does not
    /// answer, which is a bus error to the processor.
    public func readByte(at address: UInt32) -> UInt8? {
        let register = Int(address & 15)
        switch register {
        case 0: return transmitter.status | (incoming != nil ? Transmit.netBusy : 0)
        case 1: return transmitter.mask
        case 2:
            // The turbo boards' ROM, having taken the twisted pair's bit away, reads this
            // register through a routine that survives a bus error, up to ten times, and
            // goes back to the twisted pair when no read is answered ($01009532-$0100955C,
            // $01008E0A). Nothing is attached to the other connector, so none is. In
            // loopback the ROM's test reads it plainly.
            return turbo && transmitMode & (Mode.twistedPair | Mode.loopback) == 0 ? nil : receiver.status
        case 3: return receiver.mask
        case 4: return transmitMode
        case 5: return match.mode
        case 6:
            // Write only on the MB8795B. The turbo boards' controller shows in bit 6 that
            // the twisted pair it was told to use has no link (the ROM tests the bit at
            // $010094E8 and then tries the other connector).
            return turbo && transmitMode & Mode.twistedPair != 0 && network == nil ? 0x40 : 0
        case 7 where turbo: return lowFourBitsOfWhereTheLastFrameEnded
        case 8...13: return match[register - 8]
        default: return 0       // the two bytes of the transmitted-bits count, and the reserved one
        }
    }

    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) {
        let register = Int(address & 15)
        switch register {
        // On the turbo boards a 1 clears ready as well, which comes back when a frame has gone:
        // the ROM writes $FF, starts the transmission and waits for bit 7 ($01009390, $01009422,
        // $0100956C).
        case 0: transmitter.clear(value, turbo: turbo)
        case 1: transmitter.setMask(value, turbo: turbo)
        case 2: receiver.clear(value, turbo: turbo)
        case 3: receiver.setMask(value, turbo: turbo)
        case 4:
            // Bits 7-4 are the MB8795B's count of collisions, read only; the turbo boards'
            // controller has its start bit there.
            transmitMode = turbo ? value : value & 0x0F
            modeWritten = true
        case 5:
            match.mode = value
            modeWritten = true
        case 6: if value & 0x80 != 0 { hold() } else { isHeld = false }
        case 8...13: match[register - 8] = value
        default: break
        }
        drivePins(&interrupts)
    }

    private func drivePins(_ interrupts: inout UInt32) {
        interrupts &= ~(Self.rxIRQ | Self.txIRQ)
        if transmitter.isAsserted { interrupts |= Self.txIRQ }
        if receiver.isAsserted { interrupts |= Self.rxIRQ }
    }

    /// The board's reset, as at power up: the chip is as `init()` leaves it, held, with no mask, mode
    /// or node address. (Register 6 alone leaves those three as they are.) Without this a board
    /// reset while its system runs keeps that system's masks and modes, and a turbo board, whose
    /// software lets the chip go before it writes them, takes a frame and interrupts too early.
    public mutating func reset(interrupts: inout UInt32) {
        hold()
        transmitter.setMask(0, turbo: turbo)
        receiver.setMask(0, turbo: turbo)
        transmitMode = 0
        match = AddressMatch()
        lowFourBitsOfWhereTheLastFrameEnded = 0
        drivePins(&interrupts)
    }

    /// The reset state: nothing under way, the transmitter ready, no receive status. Modes,
    /// masks and the node address are the software's to set. (The turbo boards' ROM and
    /// kernels write $FF to the transmit status before they look at it, so what their
    /// controller shows there after a reset is not known; it is given the same.)
    private mutating func hold() {
        isHeld = true
        outgoing.removeAll(keepingCapacity: true)
        incoming = nil
        onTheWire = nil
        transmitter.status = Transmit.ready
        receiver.status = 0
    }

    // MARK: The link

    /// Where frames go now. `twistedPair` is the connector a board that is not turbo has
    /// selected outside the chip; the turbo boards' controller selects it itself.
    public func link(twistedPair: Bool) -> Link {
        let loopbackBit = transmitMode & Mode.loopback != 0
        // The ROM's test gets its own frames back: with the bit set on the turbo boards, with it
        // clear on the MB8795B, whose LBC pin is its complement and puts the encoder into
        // loopback. That pin does nothing for the twisted pair: the ROM and the kernels send
        // there with the bit clear.
        if turbo ? loopbackBit : !twistedPair && !loopbackBit { return .loopback }
        // An MB8795B board's network is on whichever connector its software uses, as MacXT2's
        // is. The turbo boards' ROM sets the twisted pair's bit and then waits; nothing is
        // attached to their other connector (the ROM's probe of it, at register 2, shows how
        // the board says so).
        let hasConnector = turbo ? transmitMode & Mode.twistedPair != 0 : true
        if hasConnector && network != nil { return .network }
        return turbo || twistedPair ? .nothingAttached : .openThinWire
    }

    // MARK: What is due

    /// From one frame's arrival to the next while the longest frames come.
    public var pace: Int { wire.time(ofFrameBytes: 1518) }

    /// How long the host's network goes unlooked at while nothing is known to be coming, in
    /// microseconds: MacXT2 looks at its network once in a millisecond of the machine's time.
    public static let hostNetworkLookInterval = 1000

    /// Does what is due now: sends what the transmit channel holds, takes the frame the wire has
    /// carried here, and moves the frame at the receiver on through the DMA channel. The machine
    /// asks when the guest has started something (a CSR of an Ethernet channel or a mode register
    /// written) and when the time this answers is over: the microseconds until something can be
    /// due without the guest's doing. Frames that come while the chip is held in reset, or has no
    /// network on its connector, go by unheard: none waits for it.
    public mutating func attend<DMA: EthernetDMA>(link: Link, now: UInt64, dma: inout DMA,
                                                  ram: inout [UInt8], interrupts: inout UInt32) throws -> Int {
        guard !isHeld else {
            hearNothing()
            return Self.hostNetworkLookInterval
        }
        send(link, &dma, ram, &interrupts)
        if link == .network { takeFromTheWire(now: now, dma) } else { hearNothing() }
        try store(link, &dma, &ram, &interrupts)
        drivePins(&interrupts)
        // A frame that waits for the channel, at the receiver or on the wire, is come back to
        // after the time of the shortest, should the guest not start anything before.
        if incoming != nil { return wire.time(ofFrameBytes: 64) }
        guard let arrives = onTheWire?.arrives else { return Self.hostNetworkLookInterval }
        return arrives > now ? Int(arrives - now) : wire.time(ofFrameBytes: 64)
    }

    private mutating func hearNothing() {
        onTheWire = nil
        for _ in 0..<256 where network?.receive() == nil { return }
    }

    /// A frame of the network's is at the receiver when the wire has carried it: its own time
    /// on the wire after the frame before it, or at once if the wire was silent for longer. The
    /// wire then waits, as no real one does, until the receiver is free and the driver has
    /// answered for the frame before (MacXT2: "its buffer's end is known only from the channel's
    /// saved limit, which a second frame would replace").
    private mutating func takeFromTheWire<DMA: EthernetDMA>(now: UInt64, _ dma: DMA) {
        startOnTheWire(now: now)
        guard let (frame, arrives) = onTheWire, arrives <= now,
              incoming == nil, !dma.rxFault, !dma.receiveChannelAwaitsItsDriver else { return }
        onTheWire = nil
        lastArrival = now
        arrive(frame)
        startOnTheWire(now: now)
    }

    private mutating func startOnTheWire(now: UInt64) {
        guard onTheWire == nil, let frame = network?.receive() else { return }
        let afterTheFrameBefore = lastArrival.map { $0 + UInt64(wire.time(ofFrameBytes: frame.count)) } ?? now
        onTheWire = (frame, max(now, afterTheFrameBefore))
    }

    /// A frame arrives, from the network or from the chip's own transmitter.
    private mutating func arrive(_ frame: [UInt8]) {
        if incoming == nil, match.takes(frame, turbo: turbo) { incoming = (FrameCheck.complete(frame), 0) }
    }

    /// Hands the frame at the receiver to the DMA channel.
    private mutating func store<DMA: EthernetDMA>(_ link: Link, _ dma: inout DMA, _ ram: inout [UInt8],
                                                  _ interrupts: inout UInt32) throws {
        guard let (frame, before) = incoming else { return }
        var taken = before
        defer { if taken < frame.count, taken > before { incoming?.taken = taken } }
        try dma.ethernetReceive(frame, position: &taken, ram: &ram, interrupts: &interrupts)
        if taken == before {
            // Nowhere to put a byte: the frame is lost.
            receiver.status |= Receive.overflow
            incoming = nil
        } else if taken >= frame.count {
            receiver.status |= Receive.packetOK
            lowFourBitsOfWhereTheLastFrameEnded = UInt8(dma.rxLimit & 15)
            // The transmitter's own frame came back.
            if link == .loopback { transmitter.status |= Transmit.received }
            incoming = nil
        }
    }

    /// Sends what the transmit channel has.
    private mutating func send<DMA: EthernetDMA>(_ link: Link, _ dma: inout DMA, _ ram: [UInt8],
                                                 _ interrupts: inout UInt32) {
        // The transmitter defers to a frame coming in. The MB8795B sends whenever its
        // channel has bytes; the turbo boards' controller when its start bit is set.
        guard incoming == nil, turbo ? transmitMode & Mode.start != 0 : transmitter.status & Transmit.ready != 0 else { return }
        let held = outgoing.count
        let last = dma.ethernetTransmit(into: &outgoing, ram: ram, interrupts: &interrupts)
        guard let last, !dma.txFault else {
            // The channel stopped with a frame begun, or faulted: the bytes ran out.
            if held > 0 || dma.txFault { transmitter.status |= Transmit.underflow }
            outgoing.removeAll(keepingCapacity: true)
            return
        }
        guard outgoing.count > held else { return }
        if !turbo {
            // A transmission begins: these two are cleared.
            transmitter.status &= ~(Transmit.received | Transmit.shorted)
            // The channel's limit lies 15 bytes behind the data on these boards.
            outgoing.removeLast(min(outgoing.count - held, 15))
            // The channel's limit carries a flag at the frame's end, and without it more is to
            // come. The turbo boards send every buffer as a frame.
            guard last || outgoing.count == held else { return }
        }
        if outgoing.count > held {
            switch link {
            case .network:
                framesSent &+= 1
                network?.transmit(outgoing)
            case .loopback: arrive(outgoing)
            // The frame has gone, to nobody, and the chip knows no better (MacXT2).
            case .nothingAttached: break
            // "Set when the 16th collision for a single packet aborts transmission" (data sheet).
            // NeXT's kernel looks for exactly this on this connector to learn that the cable is
            // not there: _en_tx_dmaintr ($0409C66A) counts an error for bit 1 and has _en_jam try
            // the twisted pair. Without it the kernel waits for its receiver to have been silent.
            case .openThinWire: transmitter.status |= Transmit.sixteenCollisions
            }
        }
        outgoing.removeAll(keepingCapacity: true)
        if turbo { transmitter.status |= Transmit.ready }
    }
}
