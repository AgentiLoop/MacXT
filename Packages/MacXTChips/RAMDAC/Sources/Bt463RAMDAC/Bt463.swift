// Manual: the Bt463's host interface as NetBSD's bt463reg.h gives it from Brooktree's data
//   sheet (the four ports, the register addresses and their numbers of cycles, 528 palette
//   entries). What a guest does with the chip was measured (this module's CLEANROOM_SPEC.md,
//   "Bt463: evidence"): the ROMs and both systems write the address, the palette, the
//   command and mask registers, the window type table and the cursor colours, and read
//   back only the test register, once, in the NeXTdimension's ROM.

public struct Bt463 {
    private var address = 0
    private var cycle = 0
    private var registers = [UInt8](repeating: 0, count: 0x310 * 3)
    private var palette = [UInt8](repeating: 0, count: 528 * 3)

    public init() {}

    /// The number of byte cycles one access to the register at the address takes; 0 where
    /// there is no register. The ID (0x200) and the revision (0x220) are read only.
    private var cycles: Int {
        switch address {
        case 0x100, 0x101, 0x20E, 0x20F, 0x300...0x30F: 3
        case 0x200...0x203, 0x205...0x20D, 0x220: 1
        default: 0
        }
    }

    private var readOnly: Bool { address == 0x200 || address == 0x220 }

    private mutating func advance(past cycles: Int) {
        cycle += 1
        if cycle == cycles {
            cycle = 0
            address = (address + 1) & 0xFFF
        }
    }

    public mutating func readByte(_ register: UInt32) -> UInt8 {
        switch register & 3 {
        case 0: return UInt8(truncatingIfNeeded: address)
        case 1: return UInt8(address >> 8)
        case 2:
            let count = cycles
            guard count != 0 else { return 0 }
            let value = readOnly ? 0 : registers[address * 3 + cycle]
            advance(past: count)
            return value
        default:
            let value = address < 528 ? palette[address * 3 + cycle] : 0
            advance(past: 3)
            return value
        }
    }

    public mutating func writeByte(_ value: UInt8, register: UInt32) {
        switch register & 3 {
        case 0:
            address = (address & 0xF00) | Int(value)
            cycle = 0
        case 1:
            address = (address & 0x0FF) | (Int(value & 15) << 8)
            cycle = 0
        case 2:
            let count = cycles
            guard count != 0 else { return }
            if !readOnly { registers[address * 3 + cycle] = value }
            advance(past: count)
        default:
            if address < 528 { palette[address * 3 + cycle] = value }
            advance(past: 3)
        }
    }
}
