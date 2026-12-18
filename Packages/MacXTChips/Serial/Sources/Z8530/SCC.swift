// Manual: Zilog Z8530 SCC Serial Communications Controller Technical Manual: read registers RR0,
//   RR1, RR2, RR3, RR8, RR10, RR12, RR13 and RR15; write registers WR0-WR15 with the WR9 channel
//   and hardware resets.
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md.

public struct SCC {
    public enum Unsupported: Error, CustomStringConvertible {
        case dmaRequest
        public var description: String { "Unimplemented SCC DMA request mode (WR1 bit 7)" }
    }
    private struct Port {
        var written = [UInt8](repeating: 0, count: 16)
        var status: UInt8 = 0
        var errors: UInt8 = 0
        var synchronous: UInt8 = 0
        var received: UInt8 = 0
    }
    private var ports = [Port(), Port()]
    private var selected = 0
    private var master: UInt8 = 0
    private var pending: UInt8 = 0

    public init() { reset() }

    private mutating func clear(_ port: Int, hardware: Bool) {
        let masks: [(Int, UInt8, UInt8)] = [
            (0, 0, 0), (1, 0x24, 0), (3, 0xFE, 0), (4, 0xFB, 4), (5, 0x61, 0),
            (10, hardware ? 0 : 0x60, 0), (11, hardware ? 0 : 0xFF, hardware ? 8 : 0),
            (14, hardware ? 0xC0 : 0xC3, 0x20), (15, 0, 0xF8)
        ]
        for (register, keep, set) in masks {
            ports[port].written[register] = (ports[port].written[register] & keep) | set
        }
        ports[port].status = (ports[port].status & 0xB8) | 0x44
        ports[port].errors = (ports[port].errors & 1) | 6
        ports[port].synchronous &= 0x40
        pending &= ~(port == 0 ? 0x38 : 7)
    }

    public mutating func reset() {
        clear(0, hardware: true)
        clear(1, hardware: true)
        master = (master & 3) | 0xC0
        selected = 0
    }

    public var interruptRequest: Bool { pending & 0x3F != 0 && master & 8 != 0 }
    public var transmitRequest: Bool { ports[0].written[1] & 0xE0 == 0xC0 }
    public mutating func transmitRequested(_ value: UInt8) { send(0, value) }

    public mutating func send(_ channel: Int, _ value: UInt8) {
        let port = channel == 0 ? 0 : 1
        if ports[port].written[14] & 0x10 != 0 {
            ports[port].received = value
            ports[port].status |= 1
            if ports[port].written[1] & 0x18 != 0 { pending |= port == 0 ? 0x20 : 4 }
        }
        if ports[port].written[1] & 2 != 0 { pending |= port == 0 ? 0x10 : 2 }
    }

    public mutating func dataRead(_ channel: Int) -> UInt8 {
        let port = channel == 0 ? 0 : 1
        ports[port].status &= ~1
        pending &= ~(port == 0 ? 0x20 : 4)
        return ports[port].received
    }

    public mutating func controlRead(_ channel: Int) -> UInt8 {
        let port = channel == 0 ? 0 : 1
        let register = selected
        selected = 0
        switch register {
        case 0: return ports[port].status
        case 1: return ports[port].errors
        case 2:
            let base = ports[0].written[2]
            guard port != 0 else { return base }
            let priorities: [(UInt8, UInt8, UInt8)] = [
                (0x20, 0x30, 0x0C), (0x10, 0x10, 8), (8, 0x50, 0x0A),
                (4, 0x20, 4), (2, 0, 0), (1, 0x40, 2)
            ]
            for (bit, high, low) in priorities where pending & bit != 0 {
                return base | (master & 0x10 != 0 ? high : low)
            }
            return base | (master & 0x10 != 0 ? 0x60 : 6)
        case 3: return port == 0 ? pending : 0
        case 8: return dataRead(port)
        case 10: return ports[port].synchronous
        case 12, 13, 15: return ports[port].written[register]
        default: return 0
        }
    }

    public mutating func controlWrite(_ channel: Int, _ value: UInt8) throws {
        let port = channel == 0 ? 0 : 1
        let register = selected
        selected = 0
        if register == 0 {
            selected = Int(value & 7) + (value & 0x38 == 8 ? 8 : 0)
            if value & 0x38 == 0x28 { pending &= ~(port == 0 ? 0x10 : 2) }
            return
        }
        if register == 1 {
            if value & 0x80 != 0 && !(port == 0 && value & 0xE0 == 0xC0) { throw Unsupported.dmaRequest }
            if value & 2 == 0 { pending &= ~(port == 0 ? 0x10 : 2) }
            if value & 0x18 == 0 { pending &= ~(port == 0 ? 0x20 : 4) }
            if value & 1 == 0 { pending &= ~(port == 0 ? 8 : 1) }
        }
        if register == 9 {
            master = value
            switch value & 0xC0 {
            case 0x80: clear(0, hardware: false); master &= ~0x20
            case 0x40: clear(1, hardware: false); master &= ~0x20
            case 0xC0: reset(); master = value & ~0x20
            default: break
            }
        } else {
            ports[port].written[register] = value
            if register == 8 { send(port, value) }
        }
    }
}
