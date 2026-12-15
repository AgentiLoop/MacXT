// Brooktree Bt463 RAMDAC host interface (four byte ports), written from CLEANROOM_SPEC.md.
// Port 0/1: internal address low/high. Port 2: control registers. Port 3: colour palette.
// Multi-byte entries are transferred one byte per cycle, red/green/blue in turn.

public struct Bt463 {
    private var address = 0          // 12 bits
    private var component = 0        // byte position in the current entry
    private var windowLatch: UInt32 = 0
    private var registers = [UInt32](repeating: 0, count: 0x310)
    private var palette = [UInt8](repeating: 0, count: 528 * 3)

    public init() {}

    public mutating func readByte(_ register: UInt32) -> UInt8 {
        switch register & 3 {
        case 0:
            component = 0
            return UInt8(address & 0xFF)
        case 1:
            component = 0
            return UInt8(address >> 8)
        case 2:
            return registerPort(write: nil)
        default:
            return palettePort(write: nil)
        }
    }

    public mutating func writeByte(_ value: UInt8, register: UInt32) {
        switch register & 3 {
        case 0:
            address = address & 0xF00 | Int(value)
            component = 0
        case 1:
            address = address & 0x0FF | Int(value & 0x0F) << 8
            component = 0
        case 2:
            _ = registerPort(write: value)
        default:
            _ = palettePort(write: value)
        }
    }

    /// Bytes per access of the register at `address`; 0 where there is none.
    private static func width(_ address: Int) -> Int {
        switch address {
        case 0x100...0x101, 0x20E...0x20F, 0x300...0x30F: return 3
        case 0x200...0x203, 0x205...0x20D, 0x220: return 1
        default: return 0
        }
    }

    private mutating func palettePort(write value: UInt8?) -> UInt8 {
        defer { finish(width: 3) }
        guard address < 528 else { return 0 }
        let index = address * 3 + component
        if let value { palette[index] = value }
        return palette[index]
    }

    private mutating func registerPort(write value: UInt8?) -> UInt8 {
        let width = Bt463.width(address)
        if width == 0 { return 0 }
        defer { finish(width: width) }

        if address == 0x200 { return 0x2A }
        if address == 0x220 { return 0x0A }

        let shift = UInt32(width == 1 ? 0 : component * 8)
        if address >= 0x300 {
            if let value {
                if component == 0 { windowLatch = 0 }
                windowLatch = windowLatch & ~(0xFF << shift) | UInt32(value) << shift
                if component == 2 { registers[address] = windowLatch }
            } else if component == 0 {
                windowLatch = registers[address]
            }
            return UInt8(truncatingIfNeeded: windowLatch >> shift)
        }

        if let value {
            registers[address] = registers[address] & ~(0xFF << shift) | UInt32(value) << shift
        }
        return UInt8(truncatingIfNeeded: registers[address] >> shift)
    }

    private mutating func finish(width: Int) {
        component += 1
        if component >= width {
            component = 0
            address = (address + 1) & 0xFFF
        }
    }
}
