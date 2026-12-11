// Clean-room Fujitsu MB8795 Ethernet controller, written from CLEANROOM_SPEC.md only.

public protocol EthernetDMA {
    var ethernetReceiveArmed: Bool { get }
    var transmitBusException: Bool { get }
    mutating func ethernetReceive(_ bytes: [UInt8], position: inout Int, endOfChain: Bool,
                                  ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func ethernetTransmit(into bytes: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool?
}

public protocol NetworkAttachment: AnyObject, Sendable {
    func transmit(_ frame: [UInt8])
    func receive() -> [UInt8]?
}

/// Register offsets in the 16-byte window.
private enum Reg: UInt32 {
    case txStatus = 0, txMask, rxStatus, rxMask, txMode, rxMode, resetLatch, nibble
    case id0, id1, id2, id3, id4, id5, aux, unused
}

/// Per-variant bit masks for the status/mask registers: (turbo, original).
private struct Variant {
    let txClear: UInt8, txMask: UInt8, rxClear: UInt8, rxMask: UInt8
    static let turbo = Variant(txClear: 0xBE, txMask: 0xBE, rxClear: 0xDF, rxMask: 0xDF)
    static let classic = Variant(txClear: 0x0F, txMask: 0xAF, rxClear: 0x8F, rxMask: 0x9F)
}

/// A frame being handed to receive DMA.
private struct Reception {
    var bytes: [UInt8]
    var position = 0
    var chained = false
    var done: Bool { position >= bytes.count }
}

public struct Ethernet {
    public struct BusError: Error {
        public let address: UInt32
        public let write: Bool
    }

    public enum Link { case disconnected, loopback, thinWire, twistedPair }

    public static let speeds = [10, 100, 1000, 2500]
    public static let receiveInterrupt: UInt32 = 0x0000_0200
    public static let transmitInterrupt: UInt32 = 0x0000_0400

    // TXSTAT bits
    private static let txReady: UInt8 = 0x80
    private static let txBusy: UInt8 = 0x40
    private static let txLoopedBack: UInt8 = 0x20
    private static let txUnderflow: UInt8 = 0x08
    private static let txNoCarrier: UInt8 = 0x02
    // RXSTAT bits
    private static let rxOK: UInt8 = 0x80
    private static let rxOverflow: UInt8 = 0x01

    private static let window: ClosedRange<UInt32> = 0x0200_6000...0x0200_6FFF
    private static let dmaTrailer = 15
    private static let idlePoll = 500

    public var network: (any NetworkAttachment)?
    public var turbo = false
    public var megabitsPerSecond = 10
    public var modeWritten = false

    private var txStatus: UInt8 = 0x80
    private var txMask: UInt8 = 0
    private var rxStatus: UInt8 = 0
    private var rxMask: UInt8 = 0
    private var txMode: UInt8 = 0
    private var rxMode: UInt8 = 0
    private var resetLatch: UInt8 = 0
    private var auxLatch: UInt8 = 0
    private var nodeID = [UInt8](repeating: 0, count: 6)

    private var held = true
    private var outgoing: [UInt8] = []
    private var incoming: Reception?
    private var holdStart: UInt64?
    private var interval = idlePoll

    public init() {}

    public var pace: Int { max(1, 5000 / megabitsPerSecond) }

    private var variant: Variant { turbo ? .turbo : .classic }

    public static func register(_ address: UInt32, turbo: Bool = false) -> UInt32? {
        guard window.contains(address) else { return nil }
        let offset = address & (turbo ? 0x0F : 0x1F)
        return offset < 16 ? offset : nil
    }

    // MARK: Registers

    public mutating func reset(interrupts: inout UInt32) {
        held = true
        outgoing.removeAll()
        incoming = nil
        holdStart = nil
        interval = Self.idlePoll
        txStatus = turbo ? 0 : Self.txReady
        rxStatus = 0
        updateInterrupts(&interrupts)
    }

    public func readByte(at address: UInt32, savedNibble: UInt8 = 0) throws -> UInt8 {
        guard let offset = Self.register(address, turbo: turbo), let reg = Reg(rawValue: offset) else {
            throw BusError(address: address, write: false)
        }
        switch reg {
        case .txStatus: return txStatus
        case .txMask: return txMask
        case .rxStatus:
            if turbo && txMode & 0x06 == 0 { throw BusError(address: address, write: false) }
            return rxStatus
        case .rxMask: return rxMask
        case .txMode: return txMode
        case .rxMode: return rxMode
        case .resetLatch:
            guard turbo else { return resetLatch }
            return (held ? 0x80 : 0) | (txMode & 0x04 != 0 && network == nil ? 0x40 : 0)
        case .nibble: return turbo ? savedNibble & 0x0F : 0
        case .id0, .id1, .id2, .id3, .id4, .id5: return nodeID[Int(offset - 8)]
        case .aux: return turbo ? 0 : auxLatch
        case .unused: return 0
        }
    }

    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) {
        guard let offset = Self.register(address, turbo: turbo), let reg = Reg(rawValue: offset) else { return }
        let v = variant
        switch reg {
        case .txStatus: txStatus &= ~(value & v.txClear)
        case .txMask: txMask = value & v.txMask
        case .rxStatus: rxStatus &= ~(value & v.rxClear)
        case .rxMask: rxMask = value & v.rxMask
        case .txMode: txMode = value; modeWritten = true
        case .rxMode: rxMode = value; modeWritten = true
        case .resetLatch:
            resetLatch = value
            if value & 0x80 != 0 { reset(interrupts: &interrupts) } else { held = false }
        case .id0, .id1, .id2, .id3, .id4, .id5: nodeID[Int(offset - 8)] = value
        case .aux: auxLatch = value
        case .nibble, .unused: break
        }
        updateInterrupts(&interrupts)
    }

    public func link(twistedPair: Bool, thinWireOnly: Bool) -> Link {
        let cabled = network != nil
        if turbo {
            if txMode & 0x02 != 0 { return .loopback }
            return txMode & 0x04 != 0 && cabled ? .twistedPair : .disconnected
        }
        if twistedPair && !thinWireOnly { return cabled ? .twistedPair : .disconnected }
        if txMode & 0x02 == 0 { return .loopback }
        return thinWireOnly && cabled ? .thinWire : .disconnected
    }

    private mutating func updateInterrupts(_ interrupts: inout UInt32) {
        interrupts &= ~(Self.transmitInterrupt | Self.receiveInterrupt)
        if txStatus & txMask != 0 { interrupts |= Self.transmitInterrupt }
        if rxStatus & rxMask != 0 { interrupts |= Self.receiveInterrupt }
    }

    // MARK: Receive path

    private func accepts(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 6 else { return false }
        let destination = frame[0..<6]
        let broadcast = destination.allSatisfy { $0 == 0xFF }
        if turbo {
            guard rxMode & 0x80 != 0 else { return false }
            return rxMode & 0x01 != 0 || broadcast || (rxMode & 0x02 != 0 && destination.elementsEqual(nodeID))
        }
        let compared = rxMode & 0x10 != 0 ? 5 : 6
        let own = destination.prefix(compared).elementsEqual(nodeID.prefix(compared))
        let multicast = frame[0] & 0x01 != 0
        switch rxMode & 0x03 {
        case 0: return false
        case 1:
            let group = multicast && frame[0] & 0xFE == nodeID[0] && frame[1...2].elementsEqual(nodeID[1...2])
            return broadcast || own || group
        case 2: return broadcast || own || multicast
        default: return true
        }
    }

    private mutating func enqueue(_ frame: [UInt8]) {
        guard incoming == nil, accepts(frame) else { return }
        var padded = frame
        padded.append(contentsOf: repeatElement(0, count: max(4, 64 - frame.count)))
        incoming = Reception(bytes: padded)
        txStatus |= Self.txBusy
    }

    private mutating func receiveStep<DMA: EthernetDMA>(loopback: Bool, dma: inout DMA,
                                                        ram: inout [UInt8], interrupts: inout UInt32) throws -> Bool {
        guard var r = incoming else { return false }
        let before = r.position
        try dma.ethernetReceive(r.bytes, position: &r.position, endOfChain: r.chained, ram: &ram, interrupts: &interrupts)
        let advanced = r.position != before
        if !advanced {
            rxStatus |= Self.rxOverflow
            if turbo { rxMode &= ~0x80 }
        } else if !r.done {
            r.chained = true
            incoming = r
            return true
        } else {
            rxStatus |= Self.rxOK
            if loopback { txStatus |= Self.txLoopedBack }
        }
        incoming = nil
        txStatus &= ~Self.txBusy
        return advanced
    }

    // MARK: Transmit path

    private mutating func transmitStep<DMA: EthernetDMA>(link: Link, dma: inout DMA,
                                                         ram: [UInt8], interrupts: inout UInt32) -> Bool {
        let enabled = turbo ? txMode & 0x80 != 0 : txStatus & Self.txReady != 0
        guard txStatus & Self.txBusy == 0, enabled else { return false }

        let start = outgoing.count
        guard let end = dma.ethernetTransmit(into: &outgoing, ram: ram, interrupts: &interrupts) else {
            if !outgoing.isEmpty { abortTransmit() }
            return false
        }
        if dma.transmitBusException { abortTransmit(); return false }
        let chunk = outgoing.count - start
        guard chunk > 0 else { return false }

        if !turbo { txStatus &= ~0x30 }
        if link == .disconnected {
            txStatus |= Self.txNoCarrier
            outgoing.removeAll()
        } else {
            if !turbo {
                guard chunk > Self.dmaTrailer else { outgoing.removeAll(); return true }
                outgoing.removeLast(Self.dmaTrailer)
            }
            if turbo || end {
                let frame = outgoing
                outgoing.removeAll()
                if link == .thinWire || link == .twistedPair { network?.transmit(frame) }
                if link == .thinWire || link == .loopback { enqueue(frame) }
            }
        }
        if turbo { txStatus |= Self.txReady }
        return true
    }

    private mutating func abortTransmit() {
        txStatus |= Self.txUnderflow
        outgoing.removeAll()
    }

    // MARK: Scheduling

    public mutating func io<DMA: EthernetDMA>(link: Link, now: UInt64, dma: inout DMA,
                                              ram: inout [UInt8], interrupts: inout UInt32) throws -> Int? {
        if held { return nil }
        var moved = false

        if incoming == nil && (link == .thinWire || link == .twistedPair) {
            let since = holdStart ?? now
            if megabitsPerSecond > 10 && !dma.ethernetReceiveArmed && now &- since < UInt64(Self.idlePoll) {
                holdStart = since
            } else {
                holdStart = nil
                for _ in 0..<256 {
                    guard incoming == nil, let frame = network?.receive() else { break }
                    enqueue(frame)
                    moved = true
                }
            }
        }

        if try receiveStep(loopback: link == .loopback, dma: &dma, ram: &ram, interrupts: &interrupts) { moved = true }
        if transmitStep(link: link, dma: &dma, ram: ram, interrupts: &interrupts) { moved = true }
        updateInterrupts(&interrupts)

        if megabitsPerSecond == 10 { return incoming == nil ? Self.idlePoll : 40 }
        if incoming != nil { return max(1, 400 / megabitsPerSecond) }
        interval = moved ? pace : min(Self.idlePoll, interval * 2)
        guard let start = holdStart else { return interval }
        return max(interval, Self.idlePoll - Int(truncatingIfNeeded: now &- start))
    }
}
