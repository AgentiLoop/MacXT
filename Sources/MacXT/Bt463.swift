/// Brooktree Bt463 RAMDAC host interface at $02018100–$02018103 on color boards: address
/// low, address high, register data and palette data, with the chip's three-byte
/// auto-increment. The four host registers and their order are what NeXTSTEP's driver
/// writes and reads back here; Brooktree's own data sheet is not held by this project, so
/// the palette's internal behaviour is modelled only as far as the guest exercises it. The
/// board draws colour pixels
/// straight from video memory, so nothing stored here changes
/// the picture.
struct Bt463 {
    private var address = 0
    private var index = 0
    private var windowTypeLatch: UInt32 = 0
    private var windowTypes = [UInt32](repeating: 0, count: 16)
    private var cursorColors = [UInt8](repeating: 0, count: 12)
    private var registers = [UInt8](repeating: 0, count: 0x30)
    private var palette = [UInt8](repeating: 0, count: 0x630)

    /// Steps through the three bytes of one entry, then to the next address.
    private mutating func advance() {
        index += 1
        if index > 2 { advanceRegister() }
    }

    private mutating func advanceRegister() {
        index = 0
        address = (address + 1) & 0x0FFF
    }

    mutating func readByte(_ register: UInt32) -> UInt8 {
        switch register & 3 {
        case 0:
            index = 0
            return UInt8(address & 0xFF)
        case 1:
            index = 0
            return UInt8(address >> 8 & 0x0F)
        case 2:
            let low = address & 0xFF
            switch address & 0x0F00 {
            case 0x0100: // cursor colors
                guard low < 2 else { return 0 }
                defer { advance() }
                return cursorColors[(low & 1) * 3 + index]
            case 0x0200: // control registers
                if low == 0x20 { advanceRegister(); return 0x0A } // revision
                guard low < 0x10 else { return 0 }
                if low == 0 { advanceRegister(); return 0x2A } // ID
                if low >= 0x0E { // input and output signature
                    defer { advance() }
                    return registers[low * 3 + index]
                }
                defer { advanceRegister() }
                return registers[low * 3]
            case 0x0300: // window type table, one 24-bit entry low byte first
                guard low < 0x10 else { return 0 }
                defer { advance() }
                if index == 0 { windowTypeLatch = windowTypes[low] }
                return UInt8(truncatingIfNeeded: windowTypeLatch >> (8 * UInt32(index)))
            default: return 0
            }
        default:
            defer { advance() }
            return address < 0x210 ? palette[address * 3 + index] : 0
        }
    }

    mutating func writeByte(_ value: UInt8, register: UInt32) {
        switch register & 3 {
        case 0:
            address = address & 0x0F00 | Int(value)
            index = 0
        case 1:
            address = address & 0x00FF | Int(value & 0x0F) << 8
            index = 0
        case 2:
            let low = address & 0xFF
            switch address & 0x0F00 {
            case 0x0100:
                guard low < 4 else { return }
                cursorColors[(low & 3) * 3 + index] = value
                advance()
            case 0x0200:
                guard low < 0x10 else { return }
                if low == 0 { advanceRegister(); return } // ID is read only
                if low >= 0x0E {
                    registers[low * 3 + index] = value
                    advance()
                } else {
                    registers[low * 3] = value
                    advanceRegister()
                }
            case 0x0300:
                guard low < 0x10 else { return }
                if index == 0 { windowTypeLatch = 0 }
                windowTypeLatch |= UInt32(value) << (8 * UInt32(index))
                if index == 2 { windowTypes[low] = windowTypeLatch }
                advance()
            default: break
            }
        default:
            if address < 0x210 { palette[address * 3 + index] = value }
            advance()
        }
    }
}
