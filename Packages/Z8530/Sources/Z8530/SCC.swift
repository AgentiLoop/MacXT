// Clean-room Zilog Z8530 serial communications controller, written from CLEANROOM_SPEC.md only.

/// The three interrupt sources each channel can have pending.
private enum Source: CaseIterable {
    case receive, transmit, status

    /// Pending bit in channel B's position; channel A's sits three places higher.
    private var baseBit: UInt8 {
        switch self {
        case .receive: return 0x04
        case .transmit: return 0x02
        case .status: return 0x01
        }
    }

    func bit(_ side: Side) -> UInt8 { side == .a ? baseBit << 3 : baseBit }

    /// Vector bits OR-ed into WR2 for channel B reads: (status high, status low).
    func vectorCode(_ side: Side) -> (high: UInt8, low: UInt8) {
        switch (side, self) {
        case (.a, .receive): return (0x30, 0x0C)
        case (.a, .transmit): return (0x10, 0x08)
        case (.a, .status): return (0x50, 0x0A)
        case (.b, .receive): return (0x20, 0x04)
        case (.b, .transmit): return (0x00, 0x00)
        case (.b, .status): return (0x40, 0x02)
        }
    }
}

private enum Side: CaseIterable {
    case a, b
    init(_ channel: Int) { self = channel == 0 ? .a : .b }
}

/// One line of the reset image: write register, bits kept, bits forced on.
private struct ResetRule {
    let register: Int
    let keep: UInt8
    let force: UInt8
}

private enum ResetKind {
    case hardware, channel

    var rules: [ResetRule] {
        let hard = self == .hardware
        return [
            ResetRule(register: 0, keep: 0x00, force: 0x00),
            ResetRule(register: 1, keep: 0x24, force: 0x00),
            ResetRule(register: 3, keep: 0xFE, force: 0x00),
            ResetRule(register: 4, keep: 0xFB, force: 0x04),
            ResetRule(register: 5, keep: 0x61, force: 0x00),
            ResetRule(register: 10, keep: hard ? 0x00 : 0x60, force: 0x00),
            ResetRule(register: 11, keep: hard ? 0x00 : 0xFF, force: hard ? 0x08 : 0x00),
            ResetRule(register: 14, keep: hard ? 0xC0 : 0xC3, force: 0x20),
            ResetRule(register: 15, keep: 0x00, force: 0xF8),
        ]
    }
}

/// Register files of one channel.
private struct Channel {
    var read = [UInt8](repeating: 0, count: 16)
    var write = [UInt8](repeating: 0, count: 16)
    var received: UInt8 = 0

    var receiveInterruptsOff: Bool { write[1] & 0x18 == 0 }
    var transmitInterruptsOn: Bool { write[1] & 0x02 != 0 }
    var localLoopback: Bool { write[14] & 0x10 != 0 }

    mutating func apply(_ kind: ResetKind) {
        for rule in kind.rules { write[rule.register] = write[rule.register] & rule.keep | rule.force }
        read[0] = read[0] & 0xB8 | 0x44
        read[1] = read[1] & 0x01 | 0x06
        read[10] &= 0x40
    }
}

public struct SCC {
    public enum Unsupported: Error, CustomStringConvertible {
        case dmaRequest
        public var description: String { "Unimplemented SCC DMA request mode (WR1 bit 7)" }
    }

    private var channels = [Channel(), Channel()]
    private var pointer = 0
    /// RR3 of channel A: pending bits of both channels.
    private var pending: UInt8 = 0
    /// The shared master interrupt control register (channel A's WR9).
    private var masterControl: UInt8 = 0

    public init() { reset() }

    // Changed in place: a get/set pair copied the channel, then its register arrays on write.
    private subscript(side: Side) -> Channel {
        get { channels[side == .a ? 0 : 1] }
        _modify { yield &channels[side == .a ? 0 : 1] }
    }

    public var interruptRequest: Bool { pending & 0x3F != 0 && masterControl & 0x08 != 0 }

    public var transmitRequest: Bool { self[.a].write[1] & 0xE0 == 0xC0 }

    public mutating func reset() {
        for side in Side.allCases { resetChannel(side, .hardware) }
        masterControl = masterControl & 0x03 | 0xC0
        pointer = 0
    }

    public mutating func transmitRequested(_ value: UInt8) { send(0, value) }

    public mutating func send(_ channel: Int, _ value: UInt8) {
        let side = Side(channel)
        if self[side].localLoopback {
            self[side].received = value
            self[side].read[0] |= 0x01
            if !self[side].receiveInterruptsOff { pending |= Source.receive.bit(side) }
        }
        if self[side].transmitInterruptsOn { pending |= Source.transmit.bit(side) }
    }

    public mutating func dataRead(_ channel: Int) -> UInt8 {
        let side = Side(channel)
        self[side].read[0] &= ~0x01
        pending &= ~Source.receive.bit(side)
        return self[side].received
    }

    public mutating func controlRead(_ channel: Int) -> UInt8 {
        let side = Side(channel)
        let selected = pointer
        pointer = 0
        switch selected {
        case 0, 1, 10: return self[side].read[selected]
        case 3: return side == .a ? pending : 0
        case 12, 13, 15: return self[side].write[selected]
        case 2: return vector(side)
        case 8: return dataRead(channel)
        default: return 0
        }
    }

    public mutating func controlWrite(_ channel: Int, _ value: UInt8) throws {
        let side = Side(channel)
        guard pointer != 0 else {
            let command = (value >> 3) & 0x07
            pointer = Int(value & 0x07) + (command == 1 ? 8 : 0)
            if command == 5 { pending &= ~Source.transmit.bit(side) }
            return
        }
        let target = pointer
        pointer = 0
        switch target {
        case 1:
            if value & 0x80 != 0 && !(side == .a && value & 0xE0 == 0xC0) { throw Unsupported.dmaRequest }
            if value & 0x02 == 0 { pending &= ~Source.transmit.bit(side) }
            if value & 0x18 == 0 { pending &= ~Source.receive.bit(side) }
            if value & 0x01 == 0 { pending &= ~Source.status.bit(side) }
            self[side].write[1] = value
        case 9:
            masterControl = value
            switch value >> 6 {
            case 0b10: resetChannel(.a, .channel)
            case 0b01: resetChannel(.b, .channel)
            case 0b11:
                reset()
                masterControl = value & ~0x20
            default: break
            }
        case 8:
            self[side].write[8] = value
            send(channel, value)
        default:
            self[side].write[target] = value
        }
    }

    private mutating func resetChannel(_ side: Side, _ kind: ResetKind) {
        self[side].apply(kind)
        // Drop that channel's pending bits.
        pending &= side == .a ? 0x07 : 0x38
        if kind == .channel { masterControl &= ~0x20 }
    }

    private func vector(_ side: Side) -> UInt8 {
        let base = self[.a].write[2]
        guard side == .b else { return base }
        let high = masterControl & 0x10 != 0
        // Highest priority first: channel A before B, receive, transmit, status.
        for s in Side.allCases {
            for source in Source.allCases where pending & source.bit(s) != 0 {
                let code = source.vectorCode(s)
                return base | (high ? code.high : code.low)
            }
        }
        return base | (high ? 0x60 : 0x06)
    }
}
