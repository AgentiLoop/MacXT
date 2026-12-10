// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
/// DMA operations supplied by the machine, not implemented by the Ethernet chip.
public protocol EthernetDMA {
    var ethernetReceiveArmed: Bool { get }
    var transmitBusException: Bool { get }
    mutating func ethernetReceive(_ bytes: [UInt8], position: inout Int, endOfChain: Bool, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func ethernetTransmit(into bytes: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool?
}

/// Frames exchanged with the emulation thread, excluding the Ethernet checksum.
public protocol NetworkAttachment: AnyObject, Sendable {
    func transmit(_ frame: [UInt8])
    func receive() -> [UInt8]?
}

/// Register facts: NetBSD sys/arch/next68k/dev/mb8795reg.h, revision 1.5.
/// Turbo register behavior, DMA trailers, synthetic CRC bytes and accelerated
/// scheduling are retained compatibility policy, not a verified chip specification.
public struct Ethernet {
    public init() {}
    public struct BusError: Error {
        public let address: UInt32
        public let write: Bool
    }
    public enum Link { case disconnected, loopback, thinWire, twistedPair }
    public var network: (any NetworkAttachment)?
    public var turbo = false
    public var megabitsPerSecond = 10
    public static let speeds = [10, 100, 1000, 2500]
    public static let receiveInterrupt: UInt32 = 0x0000_0200
    public static let transmitInterrupt: UInt32 = 0x0000_0400
    public var pace: Int { max(1, 5000 / megabitsPerSecond) }
    public var modeWritten = false

    private var transmitStatus: UInt8 = 0x80
    private var receiveStatus: UInt8 = 0
    private var transmitMask: UInt8 = 0
    private var receiveMask: UInt8 = 0
    private var transmitMode: UInt8 = 0
    private var receiveMode: UInt8 = 0
    private var nodeID = [UInt8](repeating: 0, count: 6)
    private var resetLatch: UInt8 = 0
    private var auxiliaryLatch: UInt8 = 0
    private var inReset = true
    private var outgoing: [UInt8] = []
    private struct Reception {
        public var bytes: [UInt8]
        public var position = 0
        public var chained = false
    }
    private var incoming: Reception?
    private var heldSince: UInt64?
    private var interval = 500

    public static func register(_ address: UInt32, turbo: Bool = false) -> UInt32? {
        guard (0x0200_6000..<0x0200_7000).contains(address) else { return nil }
        let offset = address & (turbo ? 15 : 31)
        return offset < 16 ? offset : nil
    }

    public mutating func reset(interrupts: inout UInt32) {
        inReset = true
        outgoing.removeAll(keepingCapacity: true)
        incoming = nil
        heldSince = nil
        interval = 500
        transmitStatus = turbo ? 0 : 0x80
        receiveStatus = 0
        checkInterrupts(&interrupts)
    }

    public func readByte(at address: UInt32, savedNibble: UInt8 = 0) throws -> UInt8 {
        guard let offset = Self.register(address, turbo: turbo) else {
            throw BusError(address: address, write: false)
        }
        switch offset {
        case 0: return transmitStatus
        case 1: return transmitMask
        case 2:
            if turbo && transmitMode & 6 == 0 { throw BusError(address: address, write: false) }
            return receiveStatus
        case 3: return receiveMask
        case 4: return transmitMode
        case 5: return receiveMode
        case 6:
            if !turbo { return resetLatch }
            return (inReset ? 0x80 : 0) | (transmitMode & 4 != 0 && network == nil ? 0x40 : 0)
        case 7: return turbo ? savedNibble & 15 : 0
        case 8...13: return nodeID[Int(offset - 8)]
        case 14: return turbo ? 0 : auxiliaryLatch
        default: return 0
        }
    }

    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) {
        guard let offset = Self.register(address, turbo: turbo) else { return }
        switch offset {
        case 0: transmitStatus &= ~(value & (turbo ? 0xBE : 0x0F))
        case 1: transmitMask = value & (turbo ? 0xBE : 0xAF)
        case 2: receiveStatus &= ~(value & (turbo ? 0xDF : 0x8F))
        case 3: receiveMask = value & (turbo ? 0xDF : 0x9F)
        case 4: transmitMode = value; modeWritten = true
        case 5: receiveMode = value; modeWritten = true
        case 6:
            resetLatch = value
            if value & 0x80 != 0 { reset(interrupts: &interrupts) } else { inReset = false }
        case 8...13: nodeID[Int(offset - 8)] = value
        case 14: auxiliaryLatch = value
        default: break
        }
        checkInterrupts(&interrupts)
    }

    public func link(twistedPair: Bool, thinWireOnly: Bool) -> Link {
        if turbo {
            if transmitMode & 2 != 0 { return .loopback }
            return transmitMode & 4 != 0 && network != nil ? .twistedPair : .disconnected
        }
        if twistedPair && !thinWireOnly { return network == nil ? .disconnected : .twistedPair }
        if transmitMode & 2 == 0 { return .loopback }
        return thinWireOnly && network != nil ? .thinWire : .disconnected
    }

    private func accepts(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 6 else { return false }
        let destination = frame.prefix(6)
        let broadcast = destination.allSatisfy { $0 == 255 }
        if turbo {
            return receiveMode & 0x80 != 0 && (receiveMode & 1 != 0 || broadcast
                || (receiveMode & 2 != 0 && destination.elementsEqual(nodeID)))
        }
        let own = frame.prefix(receiveMode & 0x10 == 0 ? 6 : 5)
            .elementsEqual(nodeID.prefix(receiveMode & 0x10 == 0 ? 6 : 5))
        let multicast = frame[0] & 1 != 0
        switch receiveMode & 3 {
        case 1: return broadcast || own || (multicast && frame[0] & 0xFE == nodeID[0]
            && frame[1...2].elementsEqual(nodeID[1...2]))
        case 2: return broadcast || own || multicast
        case 3: return true
        default: return false
        }
    }

    private mutating func enqueue(_ frame: [UInt8]) {
        guard incoming == nil, accepts(frame) else { return }
        // Host attachments omit FCS. Keep the existing synthetic padding contract.
        incoming = Reception(bytes: frame + [UInt8](repeating: 0, count: max(4, 64 - frame.count)))
        transmitStatus |= 0x40
    }

    private mutating func receiveDMA<DMA: EthernetDMA>(loopback: Bool, dma: inout DMA,
                                     ram: inout [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard var packet = incoming else { return false }
        let before = packet.position
        try dma.ethernetReceive(packet.bytes, position: &packet.position, endOfChain: packet.chained,
                                ram: &ram, interrupts: &interrupts)
        if packet.position == before {
            receiveStatus |= 1
            if turbo { receiveMode &= ~0x80 }
        } else if packet.position < packet.bytes.count {
            packet.chained = true
            incoming = packet
            return true
        } else {
            receiveStatus |= 0x80
            if loopback { transmitStatus |= 0x20 }
        }
        incoming = nil
        transmitStatus &= ~0x40
        return packet.position != before
    }

    private mutating func transmitDMA<DMA: EthernetDMA>(link: Link, dma: inout DMA,
                                      ram: [UInt8], interrupts: inout UInt32) -> Bool {
        guard transmitStatus & 0x40 == 0,
              turbo ? transmitMode & 0x80 != 0 : transmitStatus & 0x80 != 0 else { return false }
        let before = outgoing.count
        let end = dma.ethernetTransmit(into: &outgoing, ram: ram, interrupts: &interrupts)
        guard let end else {
            if !outgoing.isEmpty { transmitStatus |= 8; outgoing.removeAll(keepingCapacity: true) }
            return false
        }
        guard !dma.transmitBusException else {
            transmitStatus |= 8
            outgoing.removeAll(keepingCapacity: true)
            return false
        }
        let moved = outgoing.count != before
        guard moved else { return false }
        if !turbo { transmitStatus &= ~0x30 }
        if link == .disconnected {
            transmitStatus |= 2
            outgoing.removeAll(keepingCapacity: true)
        } else {
            if !turbo {
                // Non-Turbo guest descriptors include a 15-byte DMA trailer.
                guard outgoing.count - before > 15 else {
                    outgoing.removeAll(keepingCapacity: true)
                    return true
                }
                outgoing.removeLast(15)
            }
            if turbo || end {
                let frame = outgoing
                outgoing.removeAll(keepingCapacity: true)
                if link == .thinWire || link == .twistedPair { network?.transmit(frame) }
                if link == .thinWire || link == .loopback { enqueue(frame) }
            }
        }
        if turbo { transmitStatus |= 0x80 }
        return true
    }

    /// Polling and accelerated-link backpressure are emulator scheduling policy.
    public mutating func io<DMA: EthernetDMA>(link: Link, now: UInt64, dma: inout DMA, ram: inout [UInt8],
                     interrupts: inout UInt32) throws -> Int? {
        guard !inReset else { return nil }
        var moved = false
        if incoming == nil && (link == .thinWire || link == .twistedPair) {
            if megabitsPerSecond > 10 && !dma.ethernetReceiveArmed && now &- (heldSince ?? now) < 500 {
                heldSince = heldSince ?? now
            } else {
                heldSince = nil
                // Bound a poll even if an attachment continually supplies rejected frames.
                for _ in 0..<256 {
                    guard incoming == nil, let frame = network?.receive() else { break }
                    enqueue(frame)
                    moved = true
                }
            }
        }
        if try receiveDMA(loopback: link == .loopback, dma: &dma, ram: &ram, interrupts: &interrupts) { moved = true }
        if transmitDMA(link: link, dma: &dma, ram: ram, interrupts: &interrupts) { moved = true }
        checkInterrupts(&interrupts)
        if megabitsPerSecond == 10 { return incoming == nil ? 500 : 40 }
        if incoming != nil { return max(1, 400 / megabitsPerSecond) }
        interval = moved ? pace : min(500, interval * 2)
        if let heldSince { return max(interval, 500 - Int(now - heldSince)) }
        return interval
    }

    private func checkInterrupts(_ interrupts: inout UInt32) {
        interrupts &= ~(Self.transmitInterrupt | Self.receiveInterrupt)
        if transmitStatus & transmitMask != 0 { interrupts |= Self.transmitInterrupt }
        if receiveStatus & receiveMask != 0 { interrupts |= Self.receiveInterrupt }
    }
}
