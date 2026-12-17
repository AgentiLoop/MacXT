// Manual: none held: no NeXT or Apple manual for this controller is held by the project; behaviour
//   is in this package's CLEANROOM_SPEC.md.

public struct ADB {
    public static let interrupt: UInt32 = 0x0000_2000
    private var causes: UInt32 = 0
    private var mask: UInt32 = 0
    private var configuration: UInt32 = 0
    private var status: UInt32 = 0
    private var command: UInt32 = 0
    private var bitCount: UInt32 = 0
    private var firstData: UInt32 = 0
    private var secondData: UInt32 = 0

    public init() {}

    public static func contains(_ address: UInt32) -> Bool {
        (0x0220_8000...0x0220_80FF).contains(address)
    }

    public func longRead(_ register: UInt32) -> UInt32? {
        switch register {
        case 0x00: return causes
        case 0x08: return mask
        case 0x18: return configuration
        case 0x28: return status
        case 0x30: return command
        case 0x38: return bitCount
        case 0x80: return firstData
        case 0x88: return secondData
        default: return nil
        }
    }

    public mutating func writeLong(_ value: UInt32, register: UInt32, interrupts: inout UInt32) -> Bool {
        var updateLine = false
        switch register {
        case 0x00:
            causes &= ~value
            updateLine = true
        case 0x08:
            mask = value
            updateLine = true
        case 0x10:
            causes |= value
            updateLine = true
        case 0x18: configuration = value
        case 0x20:
            if value & 8 != 0 {
                status &= ~0x40
                causes |= 8
                updateLine = true
            }
            if value & 4 != 0 {
                if status & 0x70 != 0 {
                    causes |= 1
                } else {
                    status = (status & ~0x0A) | 4
                    if status & 0x40 == 0 { causes |= 4 }
                }
                updateLine = true
            }
            if value & 2 != 0 { status &= ~0x40 }
            if value & 1 != 0, status & 0x30 != 0, status & 0x40 == 0 {
                causes |= 1
                updateLine = true
            }
        case 0x30: command = value
        case 0x38: bitCount = value & 0x7F
        case 0x80: firstData = value
        case 0x88: secondData = value
        default: return false
        }
        if updateLine {
            interrupts = (interrupts & ~Self.interrupt) | (causes & mask == 0 ? 0 : Self.interrupt)
        }
        return true
    }
}
