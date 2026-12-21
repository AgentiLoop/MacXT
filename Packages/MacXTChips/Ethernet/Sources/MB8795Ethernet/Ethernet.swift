// The Ethernet controller of a NeXT board: Fujitsu's MB8795B on the NeXTcube and NeXTstation
// Color, and the controller of the turbo boards, which answers at the same registers.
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
//   The network start code of the Rev 3.3 v74 ROM (from $01008E5E), which has one branch
//   for the boards that are not turbo and one for the others: where the two controllers
//   differ, it shows how.
// The rest is what the ROMs and the kernels were measured to need: this module's
//   CLEANROOM_SPEC.md, Part 4.

public protocol EthernetDMA {
    var rxArmed: Bool { get }
    var txFault: Bool { get }
    var rxFault: Bool { get }
    mutating func ethernetReceive(_ bytes: [UInt8], position: inout Int, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func ethernetTransmit(into bytes: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool?
}

public extension EthernetDMA {
    var rxFault: Bool { false }
}

public protocol NetworkAttachment: AnyObject, Sendable {
    func transmit(_ frame: [UInt8])
    func receive() -> [UInt8]?
}

public struct Ethernet {
    /// Where a frame the transmitter sends goes.
    public enum Link { case disconnected, loopback, twistedPair }
    public static let speeds = [10, 100, 1000, 2500]
    public static let rxIRQ: UInt32 = 0x0000_0200
    public static let txIRQ: UInt32 = 0x0000_0400
    public var network: (any NetworkAttachment)?
    public var turbo = false
    public var megabitsPerSecond = 10
    /// A mode register was written: the machine may want the next pass sooner.
    public var modeWritten = false

    /// Bits of the transmit status register (data sheet, address 00H).
    private enum Transmit {
        static let ready: UInt8 = 0x80
        static let netBusy: UInt8 = 0x40
        static let received: UInt8 = 0x20
        static let shorted: UInt8 = 0x10
        static let underflow: UInt8 = 0x08
        static let sixteenCollisions: UInt8 = 0x02
        /// What a written 1 clears: the four error bits.
        static let clearable: UInt8 = 0x0F
        /// The mask register's bits; bits 6 and 4 are "no bit, read as 0".
        static let maskable: UInt8 = 0xAF
    }
    /// Bits of the receive status register (address 02H).
    private enum Receive {
        static let packetOK: UInt8 = 0x80
        static let overflow: UInt8 = 0x01
        static let clearable: UInt8 = 0x8F
        static let maskable: UInt8 = 0x9F
    }

    private var transmitStatus = Transmit.ready
    private var transmitMask: UInt8 = 0
    private var receiveStatus: UInt8 = 0
    private var receiveMask: UInt8 = 0
    private var transmitMode: UInt8 = 0
    private var receiveMode: UInt8 = 0
    private var node = [UInt8](repeating: 0, count: 6)
    /// The reset register's latch: the controller does nothing while it is set.
    private var inReset = true

    /// The frame being sent, as far as the DMA channel has handed it over.
    private var outgoing: [UInt8] = []
    /// The frame being received, with the four bytes of its CRC, and how much of it the DMA
    /// channel has taken.
    private var incoming: [UInt8]?
    private var received = 0

    // When to look at the host's network next (MacXT's own, 3.8).
    private var pollingSince: UInt64?
    private var interval = Ethernet.idleLimit

    public init() {}

    // MARK: Registers

    /// The register a device address selects: sixteen bytes at $02006000 (NetBSD: NEXT_P_ENET).
    public static func register(_ address: UInt32) -> UInt32? {
        let offset = address &- 0x0200_6000
        return offset < 16 ? offset : nil
    }

    /// The two interrupt pins: a status bit together with its mask bit.
    private func update(_ interrupts: inout UInt32) {
        interrupts &= ~(Self.rxIRQ | Self.txIRQ)
        if transmitStatus & transmitMask != 0 { interrupts |= Self.txIRQ }
        if receiveStatus & receiveMask != 0 { interrupts |= Self.rxIRQ }
    }

    /// The reset state: nothing under way, the transmitter ready, no receive status. Modes,
    /// masks and the node address are the software's to set. (The turbo boards' ROM and
    /// kernels write $FF to the transmit status before they look at it, so what their
    /// controller shows there after a reset is not known; it is given the same.)
    public mutating func reset(interrupts: inout UInt32) {
        inReset = true
        outgoing.removeAll(keepingCapacity: true)
        incoming = nil
        received = 0
        pollingSince = nil
        interval = Self.idleLimit
        transmitStatus = Transmit.ready
        receiveStatus = 0
        update(&interrupts)
    }

    /// The byte at an address `register(_:)` answered for; nil if the controller does not
    /// answer, which is a bus error to the processor.
    public func readByte(at address: UInt32) -> UInt8? {
        switch address & 15 {
        case 0: return transmitStatus | (incoming != nil ? Transmit.netBusy : 0)
        case 1: return transmitMask
        case 2:
            // The turbo boards' ROM, having taken the twisted pair's bit away, reads this
            // register through a routine that survives a bus error, up to ten times, and
            // goes back to the twisted pair when no read is answered ($01009532-$0100955C,
            // $01008E0A). Nothing is attached to the other connector, so none is. In
            // loopback the ROM's test reads it plainly.
            if turbo && transmitMode & 0x06 == 0 { return nil }
            return receiveStatus
        case 3: return receiveMask
        case 4: return transmitMode
        case 5: return receiveMode
        case 6:
            // Write only on the MB8795B. The turbo boards' controller shows in bit 6 that
            // the twisted pair it was told to use has no link (the ROM tests the bit at
            // $010094E8 and then tries the other connector).
            return turbo && transmitMode & 0x04 != 0 && network == nil ? 0x40 : 0
        case 8...13: return node[Int(address & 15) - 8]
        default: return 0       // the two bytes of the transmitted-bits count, and the reserved one
        }
    }

    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) {
        switch address & 15 {
        case 0:
            // A 1 clears an error bit. On the turbo boards it clears ready as well, which
            // comes back when a frame has gone: the ROM writes $FF, starts the transmission
            // and waits for bit 7 ($01009390, $01009422, $0100956C).
            transmitStatus &= ~(value & (turbo ? 0xFF : Transmit.clearable))
        case 1: transmitMask = turbo ? value : value & Transmit.maskable
        case 2: receiveStatus &= ~(value & (turbo ? 0xFF : Receive.clearable))
        case 3: receiveMask = turbo ? value : value & Receive.maskable
        case 4:
            // Bits 7-4 are the MB8795B's count of collisions, read only; the turbo boards'
            // controller has its start bit there.
            transmitMode = turbo ? value : value & 0x0F
            modeWritten = true
        case 5:
            receiveMode = value
            modeWritten = true
        case 6:
            if value & 0x80 != 0 { reset(interrupts: &interrupts) } else { inReset = false }
        case 8...13: node[Int(address & 15) - 8] = value
        default: break
        }
        update(&interrupts)
    }

    // MARK: The link

    /// Where frames go now. `twistedPair` is the connector a board that is not turbo has
    /// selected outside the chip; the turbo boards' controller selects it itself.
    public func link(twistedPair: Bool) -> Link {
        if turbo {
            // Bit 2 selects the twisted pair (the ROM sets it and then waits);
            // with bit 1 the ROM's test gets its own frames back.
            if transmitMode & 0x02 != 0 { return .loopback }
            return transmitMode & 0x04 != 0 && network != nil ? .twistedPair : .disconnected
        }
        // With the twisted pair selected frames go out whatever bit 1 says: the ROM and the
        // kernels send with it clear. On the other connector the complement of bit 1 is the
        // LBC pin, which puts the encoder into loopback; nothing is attached to that connector.
        if twistedPair { return network != nil ? .twistedPair : .disconnected }
        return transmitMode & 0x02 == 0 ? .loopback : .disconnected
    }

    // MARK: Address match (data sheet, Receive Mode, bits 1-0 and 4)

    // The turbo boards' software sets bit 7 with the mode ($82, $A2; NetBSD writes $81 and
    // $82) and sets it again when it finds it clear: the receiver's enable, which that
    // controller takes away itself. Here it is left as written and not looked at: a mode
    // other than 0 was never seen without it.
    private func accepts(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 6 else { return false }
        let mode = receiveMode & 0x03
        if mode == 0 { return false }
        if mode == 3 { return true }
        // Node ID packets; "address size" reduces the match to five bytes.
        let compared = receiveMode & 0x10 != 0 ? 5 : 6
        if frame[..<compared].elementsEqual(node[..<compared]) { return true }
        guard frame[0] & 1 != 0 else { return false }
        if frame[..<6].allSatisfy({ $0 == 0xFF }) { return true }
        // Mode 2 takes every multicast; mode 1 those "which match the first three bytes of
        // the Node ID".
        return mode == 2 || (frame[0] & 0xFE == node[0] && frame[1] == node[1] && frame[2] == node[2])
    }

    /// A frame arrives at the receiver, from the network or from the chip's own transmitter.
    private mutating func arrive(_ frame: [UInt8]) {
        guard incoming == nil, accepts(frame) else { return }
        // Pad to 60 bytes before computing the four CRC bytes handed to the host.
        let padded = frame + [UInt8](repeating: 0, count: max(0, 60 - frame.count))
        incoming = padded + Self.frameCheckSequence(of: padded)
        received = 0
    }

    // Adapted from MacXT2's EthernetController.frameCheckSequence(of:).
    // IEEE 802.3 CRC, least-significant byte first after the padded frame.
    private static func frameCheckSequence(of frame: [UInt8]) -> [UInt8] {
        var remainder: UInt32 = 0xFFFF_FFFF
        for byte in frame {
            remainder ^= UInt32(byte)
            for _ in 0..<8 { remainder = remainder & 1 != 0 ? remainder >> 1 ^ 0xEDB8_8320 : remainder >> 1 }
        }
        let checksum = ~remainder
        return [UInt8(truncatingIfNeeded: checksum), UInt8(truncatingIfNeeded: checksum >> 8),
                UInt8(truncatingIfNeeded: checksum >> 16), UInt8(truncatingIfNeeded: checksum >> 24)]
    }

    // MARK: Time

    /// Microseconds a frame of `bytes` takes on the wire at the speed selected, with the
    /// eight bytes before it and the twelve byte times of silence after it.
    private func wireMicroseconds(_ bytes: Int) -> Int { max(1, (bytes + 20) * 8 / megabitsPerSecond) }
    /// From one look at the network to the next while frames come: the time of the longest
    /// frame, so that no more arrives than the wire could carry.
    public var pace: Int { wireMicroseconds(1518) }
    /// How long a quiet link goes unlooked at, unless a frame lasts longer: MacXT's own bound.
    private static let idleLimit = 500

    /// One pass: takes a frame from the network if the receiver is free, moves the frame
    /// being received on through the DMA channel, and sends what the transmit channel holds.
    /// Answers the microseconds until the next pass, or nil while the chip is held in reset.
    public mutating func io<DMA: EthernetDMA>(link: Link, now: UInt64, dma: inout DMA,
                                              ram: inout [UInt8], interrupts: inout UInt32) throws -> Int? {
        guard !inReset else { return nil }
        var activity = false
        if incoming == nil && link == .twistedPair && !dma.rxFault {
            // A fast link with no receive buffers ready is left alone for a while.
            var look = true
            if megabitsPerSecond > 10 && !dma.rxArmed {
                if pollingSince == nil { pollingSince = now }
                look = now &- pollingSince! >= UInt64(Self.idleLimit)
            }
            if look {
                pollingSince = nil
                for _ in 0..<256 {
                    guard let frame = network?.receive() else { break }
                    activity = true
                    arrive(frame)
                    if incoming != nil { break }
                }
            }
        }
        if try receive(link, &dma, &ram, &interrupts) { activity = true }
        if transmit(link, &dma, ram, &interrupts) { activity = true }
        update(&interrupts)

        if incoming != nil { return wireMicroseconds(64) }
        interval = activity ? pace : min(max(pace, Self.idleLimit), interval * 2)
        if let start = pollingSince { return max(interval, Self.idleLimit - Int(now &- start)) }
        return interval
    }

    /// Hands the frame being received to the DMA channel. True if bytes moved.
    private mutating func receive<DMA: EthernetDMA>(_ link: Link, _ dma: inout DMA, _ ram: inout [UInt8],
                                                    _ interrupts: inout UInt32) throws -> Bool {
        guard let frame = incoming else { return false }
        let before = received
        try dma.ethernetReceive(frame, position: &received, ram: &ram, interrupts: &interrupts)
        if received == before {
            // Nowhere to put a byte: the frame is lost.
            receiveStatus |= Receive.overflow
            incoming = nil
            return false
        }
        if received >= frame.count {
            receiveStatus |= Receive.packetOK
            // The transmitter's own frame came back.
            if link == .loopback { transmitStatus |= Transmit.received }
            incoming = nil
        }
        return true
    }

    /// Sends what the transmit channel has. True if a burst was taken.
    private mutating func transmit<DMA: EthernetDMA>(_ link: Link, _ dma: inout DMA, _ ram: [UInt8],
                                                     _ interrupts: inout UInt32) -> Bool {
        // The transmitter defers to a frame coming in. The MB8795B sends whenever its
        // channel has bytes; the turbo boards' controller when its start bit is set.
        guard incoming == nil, turbo ? transmitMode & 0x80 != 0 : transmitStatus & Transmit.ready != 0 else { return false }
        let held = outgoing.count
        let last = dma.ethernetTransmit(into: &outgoing, ram: ram, interrupts: &interrupts)
        guard let last, !dma.txFault else {
            // The channel stopped with a frame begun, or faulted: the bytes ran out.
            if held > 0 || dma.txFault { transmitStatus |= Transmit.underflow }
            outgoing.removeAll(keepingCapacity: true)
            return false
        }
        var burst = outgoing.count - held
        guard burst > 0 else { return false }
        if !turbo {
            // A transmission begins: these two are cleared.
            transmitStatus &= ~(Transmit.received | Transmit.shorted)
            // The channel's limit lies 15 bytes behind the data on these boards.
            let extra = min(burst, 15)
            outgoing.removeLast(extra)
            burst -= extra
        }
        if link == .disconnected {
            // Nothing on the connector: the frame is given up after sixteen tries.
            transmitStatus |= Transmit.sixteenCollisions
            outgoing.removeAll(keepingCapacity: true)
        } else if burst == 0 {
            outgoing.removeAll(keepingCapacity: true)
        } else if turbo || last {
            // The frame is whole: on the turbo boards with every burst, on the others when the
            // channel's limit carries the end-of-packet flag.
            if link == .twistedPair { network?.transmit(outgoing) } else { arrive(outgoing) }
            outgoing.removeAll(keepingCapacity: true)
        }
        if turbo { transmitStatus |= Transmit.ready }
        return true
    }
}
