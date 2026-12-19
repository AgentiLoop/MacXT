// The NextBus interface chip (NBIC) of a NeXTcube's CPU board: its Control and ID registers
// on the board's own bus, and the registers it shows the NextBus at the top of its slot space.
// Manual: NeXT, NextBus Interface Chip Specification (1990): chapter 1, "Addressing the
//   NBIC" (a board's address space at $sxxxxxxx and its slot space at $Fsxxxxxx; the reserved
//   addresses $FsFFFFE8 to $FsFFFFFC) and chapter 4, "NBIC Registers" (Control: IGNSID0, STFWD,
//   RMCOL; ID: VALID, manufacturer, board; Interrupt and Interrupt Mask).
// NeXT's own use of it: the ROMs (Rev 2.5 v66 $0100966A, Rev 3.3 v74 $0100AD6C) and the
//   kernel's configure ($040172C6) probe for the chip and write its two registers.
// Which rule rests on which, and what was measured, is in this module's CLEANROOM_SPEC.md.

public struct InterfaceChip {
    /// Bits of the Control register (specification, figure 4-4).
    private enum Control {
        /// "Ignore Slot ID 0": the board takes the address space of two slots.
        static let ignoreSlotID0: UInt32 = 0x1000_0000
        /// "Store Forward": a write is acknowledged at once. "At power up, it is enabled."
        static let storeForward: UInt32 = 0x0800_0000
        /// "Read Modify Cycle Collision": a status the chip sets; a written 1 resets it.
        static let collision: UInt32 = 0x0400_0000
    }

    public private(set) var control: UInt32 = Control.storeForward
    /// The ID register: VALID in bit 31, the manufacturer's number, the board's number.
    public private(set) var identity: UInt32 = 0
    /// The Interrupt Mask register's bit.
    public private(set) var maskBit = false

    public init() {}

    // MARK: The board's own bus

    /// The byte of the chip's two words a device address selects: the Control register in
    /// the first word, at $02020000, and the ID register in the second.
    public static func boardRegister(_ device: UInt32) -> UInt32? {
        let offset = device &- 0x0202_0000
        return offset < 8 ? offset : nil
    }

    /// A byte read on the board's bus. The Control register can be read there; the ID
    /// register can only be written (nil: nothing answers).
    public func boardByte(_ offset: UInt32) -> UInt8? {
        offset < 4 ? UInt8(truncatingIfNeeded: control >> ((3 - offset) * 8)) : nil
    }

    public mutating func setBoardByte(_ value: UInt8, _ offset: UInt32) {
        let shift = (3 - offset & 3) * 8
        if offset < 4 {
            // The two bits software sets are kept. No collision is ever recorded, so the
            // third always reads 0.
            let kept = Control.ignoreSlotID0 | Control.storeForward
            control = (control & ~(0xFF << shift) | UInt32(value) << shift) & kept
        } else {
            identity = identity & ~(0xFF << shift) | UInt32(value) << shift
        }
    }

    // MARK: The NextBus

    /// Whether an address is on the NextBus as a NeXTcube's processor reaches it: the address
    /// spaces of the boards in the backplane's slots 2, 4 and 6 (each may take the odd slot
    /// after it as well), and the slot space at $Fsxxxxxx.
    @inlinable public static func isNextBus(_ address: UInt32) -> Bool {
        address >= 0xF000_0000 || (0x2000_0000...0x7FFF_FFFF).contains(address)
    }

    /// The register of this chip an address selects: the last 24 bytes of slot 0's slot
    /// space, by the address's low five bits ($08 Interrupt, $0C Interrupt Mask, $10 to $1C
    /// the ID). nil: no register of the chip.
    @inlinable public static func slotRegister(_ address: UInt32) -> UInt32? {
        address >= 0xF0FF_FFE8 && address <= 0xF0FF_FFFF ? address & 0x1F : nil
    }

    /// A byte read over the NextBus. Each register shows in the first byte of its word: the
    /// Interrupt register its one bit (the CPU board asks the NextBus for no interrupt), the
    /// mask its bit, and the ID one byte to a word, the most significant at $F0.
    public func slotByte(_ register: UInt32) -> UInt8 {
        switch register {
        case 0x0C: maskBit ? 0x80 : 0
        case 0x10, 0x14, 0x18, 0x1C: UInt8(truncatingIfNeeded: identity >> (24 - (register - 0x10) * 2))
        default: 0
        }
    }

    /// Over the NextBus only the Interrupt Mask register can be written.
    public mutating func setSlotByte(_ value: UInt8, _ register: UInt32) {
        if register == 0x0C { maskBit = value & 0x80 != 0 }
    }
}
