// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
/// Brooktree Bt463 MPU interface, 1991 Product Databook pp. 4-281–4-282,
/// Table 2. The board maps C1:C0 to the low two bits of $02018100–$02018103.
/// Palette, cursor and window accesses take three bytes; control accesses take one.
/// Video still comes directly from board memory; these registers do not render it.
struct Bt463 {
    private var address = 0
    private var component = 0
    private var windowLatch: UInt32 = 0
    // Register addresses index their stored words directly. Undefined locations are
    // never accessed; zero initialization is emulator policy, not a power-on value.
    private var words = [UInt32](repeating: 0, count: 0x310)
    private var palette = [UInt8](repeating: 0, count: 528 * 3)

    private var registerWidth: Int {
        switch address {
        case 0x100...0x101, 0x20E...0x20F, 0x300...0x30F: 3
        case 0x200...0x203, 0x205...0x20D, 0x220: 1
        default: 0
        }
    }

    private mutating func finish(width: Int) {
        component += 1
        if component >= width {
            component = 0
            address = (address + 1) & 0xFFF
        }
    }

    // Both directions share the address decoder and sequencing. Invalid register
    // reads return zero and hold the address, an explicit compatibility policy.
    private mutating func transfer(_ value: UInt8?, palettePort: Bool) -> UInt8 {
        if palettePort {
            defer { finish(width: 3) }
            guard address < 528 else { return 0 }
            let offset = address * 3 + component
            if let value { palette[offset] = value }
            return palette[offset]
        }
        let width = registerWidth
        guard width != 0 else { return 0 }
        defer { finish(width: width) }
        if address == 0x200 { return 0x2A }
        if address == 0x220 { return 0x0A }
        let shift = component * 8
        if (0x300...0x30F).contains(address) {
            // Latch on the first read; commit only on the third write. Increment on
            // the third cycle follows the datasheet's Additional Information rule.
            if let value {
                if component == 0 { windowLatch = 0 }
                windowLatch = (windowLatch & ~(0xFF << shift)) | UInt32(value) << shift
                if component == 2 { words[address] = windowLatch }
            } else if component == 0 {
                windowLatch = words[address]
            }
            return UInt8(truncatingIfNeeded: windowLatch >> shift)
        }
        if let value {
            let lane = width == 1 ? 0 : shift
            words[address] = (words[address] & ~(0xFF << lane)) | UInt32(value) << lane
        }
        return UInt8(truncatingIfNeeded: words[address] >> (width == 1 ? 0 : shift))
    }

    mutating func readByte(_ register: UInt32) -> UInt8 {
        switch register & 3 {
        case 0, 1:
            component = 0
            return UInt8(truncatingIfNeeded: address >> ((register & 1) * 8))
        default:
            return transfer(nil, palettePort: register & 3 == 3)
        }
    }

    mutating func writeByte(_ value: UInt8, register: UInt32) {
        switch register & 3 {
        case 0:
            address = (address & 0xF00) | Int(value)
            component = 0
        case 1:
            address = (address & 0x0FF) | (Int(value & 0x0F) << 8)
            component = 0
        default:
            _ = transfer(value, palettePort: register & 3 == 3)
        }
    }
}
