// Manual: Fujitsu MB8795 Ethernet Data Link Controller data sheet: transmit status and mask (0, 1),
//   receive status and mask (2, 3), transmit and receive mode (4, 5), reset (6), station address
//   (8-13). Register addresses and bit names: NetBSD sys/arch/next68k.
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md.

public protocol EthernetDMA {
    var rxArmed: Bool { get }
    var txFault: Bool { get }
    mutating func ethernetReceive(_ bytes: [UInt8], position: inout Int, endOfChain: Bool,
                                  ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func ethernetTransmit(into bytes: inout [UInt8], ram: [UInt8], interrupts: inout UInt32) -> Bool?
}

public protocol NetworkAttachment: AnyObject, Sendable {
    func transmit(_ frame: [UInt8])
    func receive() -> [UInt8]?
}

public struct Ethernet {
    public struct BusError: Error {
        public let address: UInt32
        public let write: Bool
    }
    public enum Link { case disconnected, loopback, twistedPair }
    public static let speeds = [10, 100, 1000, 2500]
    public static let rxIRQ: UInt32 = 0x0000_0200
    public static let txIRQ: UInt32 = 0x0000_0400
    public var network: (any NetworkAttachment)?
    public var turbo = false
    public var megabitsPerSecond = 10
    public var modeWritten = false

    private var registers: [UInt8] = [0x80] + Array(repeating: 0, count: 15)
    private var held = true
    private var outgoing: [UInt8] = []
    private var incoming: [UInt8]?
    private var received = 0
    private var offered = false
    private var pollingSince: UInt64?
    private var interval = 500

    public init() {}
    public var pace: Int { max(1, 5000 / megabitsPerSecond) }

    public static func register(_ address: UInt32, turbo: Bool = false) -> UInt32? {
        guard (0x0200_6000..<0x0200_7000).contains(address) else { return nil }
        let offset = address & (turbo ? 15 : 31)
        return offset < 16 ? offset : nil
    }

    private func update(_ interrupts: inout UInt32) {
        interrupts &= ~(Self.rxIRQ | Self.txIRQ)
        if registers[0] & registers[1] != 0 { interrupts |= Self.txIRQ }
        if registers[2] & registers[3] != 0 { interrupts |= Self.rxIRQ }
    }

    public mutating func reset(interrupts: inout UInt32) {
        held = true
        outgoing.removeAll(keepingCapacity: true)
        incoming = nil
        received = 0
        offered = false
        pollingSince = nil
        interval = 500
        registers[0] = turbo ? 0 : 0x80
        registers[2] = 0
        update(&interrupts)
    }

    public func readByte(at address: UInt32, savedNibble: UInt8 = 0) throws -> UInt8 {
        guard let decoded = Self.register(address, turbo: turbo) else {
            throw BusError(address: address, write: false)
        }
        let register = Int(decoded)
        if turbo {
            if register == 2 && registers[4] & 6 == 0 { throw BusError(address: address, write: false) }
            if register == 6 { return (held ? 0x80 : 0) | (registers[4] & 4 != 0 && network == nil ? 0x40 : 0) }
            if register == 7 { return savedNibble & 15 }
            if register == 14 { return 0 }
        }
        return registers[register]
    }

    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) {
        guard let decoded = Self.register(address, turbo: turbo) else { return }
        let register = Int(decoded)
        switch register {
        case 0: registers[0] &= ~(value & (turbo ? 0xBE : 0x0F))
        case 1: registers[1] = value & (turbo ? 0xBE : 0xAF)
        case 2: registers[2] &= ~(value & (turbo ? 0xDF : 0x8F))
        case 3: registers[3] = value & (turbo ? 0xDF : 0x9F)
        case 4, 5:
            registers[register] = value
            modeWritten = true
        case 6:
            registers[6] = value
            if value & 0x80 != 0 { reset(interrupts: &interrupts) }
            else { held = false }
        case 8...14: registers[register] = value
        default: break
        }
        update(&interrupts)
    }

    public func link(twistedPair: Bool) -> Link {
        if turbo {
            if registers[4] & 2 != 0 { return .loopback }
            return registers[4] & 4 != 0 && network != nil ? .twistedPair : .disconnected
        }
        if twistedPair { return network == nil ? .disconnected : .twistedPair }
        return registers[4] & 2 == 0 ? .loopback : .disconnected
    }

    private func accepts(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 6 else { return false }
        let mode = registers[5]
        let broadcast = frame.prefix(6).allSatisfy { $0 == 0xFF }
        if turbo {
            guard mode & 0x80 != 0 else { return false }
            return mode & 1 != 0 || broadcast || (mode & 2 != 0 && frame.prefix(6).elementsEqual(registers[8..<14]))
        }
        guard mode & 3 != 0 else { return false }
        if mode & 3 == 3 || broadcast { return true }
        let count = mode & 0x10 != 0 ? 5 : 6
        if frame.prefix(count).elementsEqual(registers[8..<(8 + count)]) { return true }
        guard frame[0] & 1 != 0 else { return false }
        return mode & 3 == 2 || (frame[0] & 0xFE == registers[8] && frame[1] == registers[9] && frame[2] == registers[10])
    }

    private mutating func enqueue(_ frame: [UInt8]) {
        guard incoming == nil, accepts(frame) else { return }
        incoming = frame + Array(repeating: 0, count: frame.count < 60 ? 64 - frame.count : 4)
        received = 0
        offered = false
        registers[0] |= 0x40
    }

    public mutating func io<DMA: EthernetDMA>(link: Link, now: UInt64, dma: inout DMA,
                                              ram: inout [UInt8], interrupts: inout UInt32) throws -> Int? {
        guard !held else { return nil }
        var activity = false
        if incoming == nil && link == .twistedPair {
            var poll = true
            if megabitsPerSecond > 10 && !dma.rxArmed {
                if pollingSince == nil { pollingSince = now }
                poll = now &- pollingSince! >= 500
            }
            if poll {
                pollingSince = nil
                for _ in 0..<256 {
                    guard let frame = network?.receive() else { break }
                    activity = true
                    enqueue(frame)
                    if incoming != nil { break }
                }
            }
        }
        if let frame = incoming {
            let before = received
            try dma.ethernetReceive(frame, position: &received, endOfChain: offered, ram: &ram, interrupts: &interrupts)
            offered = true
            if received == before {
                registers[2] |= 1
                if turbo { registers[5] &= ~0x80 }
                incoming = nil
                registers[0] &= ~0x40
            } else {
                activity = true
                if received >= frame.count {
                    registers[2] |= 0x80
                    if link == .loopback { registers[0] |= 0x20 }
                    incoming = nil
                    registers[0] &= ~0x40
                }
            }
        }
        if registers[0] & 0x40 == 0 && (turbo ? registers[4] & 0x80 != 0 : registers[0] & 0x80 != 0) {
            let before = outgoing.count
            let end = dma.ethernetTransmit(into: &outgoing, ram: ram, interrupts: &interrupts)
            if end == nil || dma.txFault {
                if !outgoing.isEmpty || dma.txFault { registers[0] |= 8 }
                outgoing.removeAll(keepingCapacity: true)
            } else if outgoing.count > before {
                activity = true
                if !turbo { registers[0] &= ~0x30 }
                if link == .disconnected {
                    registers[0] |= 2
                    outgoing.removeAll(keepingCapacity: true)
                } else if !turbo && outgoing.count - before <= 15 {
                    outgoing.removeAll(keepingCapacity: true)
                } else {
                    if !turbo { outgoing.removeLast(15) }
                    if turbo || end == true {
                        if link == .twistedPair { network?.transmit(outgoing) }
                        else { enqueue(outgoing) }
                        outgoing.removeAll(keepingCapacity: true)
                    }
                }
                if turbo { registers[0] |= 0x80 }
            }
        }
        update(&interrupts)
        if megabitsPerSecond == 10 { return incoming == nil ? 500 : 40 }
        if incoming != nil { return max(1, 400 / megabitsPerSecond) }
        interval = activity ? pace : min(500, interval * 2)
        if let start = pollingSince { return max(interval, 500 - Int(now &- start)) }
        return interval
    }
}
