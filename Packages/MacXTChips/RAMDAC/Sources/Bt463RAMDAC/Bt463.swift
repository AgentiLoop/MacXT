// Manual: Brooktree Bt463 RAMDAC data sheet: the address register pair, control registers, color
//   palette RAM and window type table.
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md.

public struct Bt463 {
    private var address = 0
    private var component = 0
    private var controls = [UInt8](repeating: 0, count: 0x310 * 3)
    private var palette = [UInt8](repeating: 0, count: 528 * 3)
    private var windowLatch = [UInt8](repeating: 0, count: 3)

    public init() {}

    private var controlWidth: Int {
        switch address {
        case 0x100...0x101, 0x20E...0x20F, 0x300...0x30F: return 3
        case 0x200...0x203, 0x205...0x20D, 0x220: return 1
        default: return 0
        }
    }

    private mutating func advance(_ width: Int) {
        component += 1
        if component >= width {
            component = 0
            address = (address + 1) & 0xFFF
        }
    }

    public mutating func readByte(_ register: UInt32) -> UInt8 {
        switch register & 3 {
        case 0:
            component = 0
            return UInt8(truncatingIfNeeded: address)
        case 1:
            component = 0
            return UInt8(address >> 8)
        case 2:
            let width = controlWidth
            guard width != 0 else { return 0 }
            let value: UInt8
            if address == 0x200 { value = 0x2A }
            else if address == 0x220 { value = 0x0A }
            else if address >= 0x300 {
                if component == 0 {
                    for byte in 0..<3 { windowLatch[byte] = controls[address * 3 + byte] }
                }
                value = windowLatch[component]
            } else { value = controls[address * 3 + (width == 1 ? 0 : component)] }
            advance(width)
            return value
        default:
            let value = address < 528 ? palette[address * 3 + component] : 0
            advance(3)
            return value
        }
    }

    public mutating func writeByte(_ value: UInt8, register: UInt32) {
        switch register & 3 {
        case 0:
            address = (address & 0xF00) | Int(value)
            component = 0
        case 1:
            address = (address & 0xFF) | (Int(value & 15) << 8)
            component = 0
        case 2:
            let width = controlWidth
            guard width != 0 else { return }
            if address >= 0x300 {
                if component == 0 { windowLatch = [value, 0, 0] }
                else { windowLatch[component] = value }
                if component == 2 {
                    for byte in 0..<3 { controls[address * 3 + byte] = windowLatch[byte] }
                }
            } else if address != 0x200 && address != 0x220 {
                controls[address * 3 + (width == 1 ? 0 : component)] = value
            }
            advance(width)
        default:
            if address < 528 { palette[address * 3 + component] = value }
            advance(3)
        }
    }
}
