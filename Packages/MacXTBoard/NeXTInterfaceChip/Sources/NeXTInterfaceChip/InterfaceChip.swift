// The NextBus interface chip of a NeXT CPU board: a control long and an ID long in board
// space, and the slot registers at the top of slot 0. Written from this module's
// CLEANROOM_SPEC.md (Part 3).
// Manual: none held: no NeXT manual for the NextBus interface chip is held by the project;
//   what is modelled is what the NeXT ROMs, NeXTSTEP 3.3 and OPENSTEP 4.2 read and write,
//   in this module's CLEANROOM_SPEC.md ([compat]).

/// The CPU board's NextBus interface chip.
public struct InterfaceChip {
    public private(set) var control: UInt32 = 0
    public private(set) var identity: UInt32 = 0
    public private(set) var irqMask: UInt8 = 0

    public init() {}

    // MARK: Where it answers

    /// Whether a device address lies in the chip's 64 KiB of board space at $02020000.
    @inlinable public static func holds(_ device: UInt32) -> Bool { device &- 0x0202_0000 < 0x1_0000 }

    /// nil: not NextBus space. `.some(nil)`: NextBus space without a register (bus error).
    /// `.some(r)`: slot register r, at $F0FFFFE8 and above.
    @inlinable public static func slotRegister(at address: UInt32) -> Int?? {
        let slotSpace = address >= 0xF000_0000 || (0x2000_0000...0x7FFF_FFFF).contains(address)
        guard slotSpace else { return nil }
        let isRegister = address >> 24 == 0xF0 && address & 0x00FF_FFFF >= 0x00FF_FFE8
        return .some(isRegister ? Int(address & 0x1F) : nil)
    }

    // MARK: Board space

    /// Byte `lane` (0 = most significant) of a long.
    private static func lane(_ lane: UInt32, of long: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: long >> ((3 - lane) * 8))
    }

    private static func setLane(_ lane: UInt32, of long: inout UInt32, to value: UInt8) {
        let shift = (3 - lane) * 8
        long = long & ~(0xFF << shift) | UInt32(value) << shift
    }

    /// A byte of board space, by its offset from $02020000; nil where nothing answers.
    public func boardByte(_ offset: UInt32) -> UInt8? {
        offset < 4 ? Self.lane(offset, of: control) : nil
    }

    /// Answers whether anything took the byte.
    public mutating func setBoardByte(_ value: UInt8, _ offset: UInt32) -> Bool {
        switch offset {
        case 0..<4: Self.setLane(offset, of: &control, to: value)
        case 4..<8: Self.setLane(offset - 4, of: &identity, to: value)
        default: return false
        }
        return true
    }

    // MARK: Slot registers

    /// A slot register: the interrupt status always reads clear.
    public func slotByte(_ register: Int) -> UInt8 {
        switch register {
        case 12: irqMask
        case 16...28 where register % 4 == 0: Self.lane(UInt32(register / 4) - 4, of: identity)
        default: 0
        }
    }

    /// Answers whether anything took the byte.
    public mutating func setSlotByte(_ value: UInt8, _ register: Int) -> Bool {
        switch register {
        case 12: irqMask = value
        case 13, 14, 15: break
        default: return false
        }
        return true
    }
}
