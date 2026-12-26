// The turbo boards' memory controller, as NeXT's software uses it. No manual is held. From the
// Rev 3.3 v74 ROM and NEXTSTEP 3.3's kernel (/sdmach, by its own symbols): the register at $20
// raises and takes back the NMI (_adb_force_NMI sets bit 0, _nmi clears the long), the low twelve
// bits of $88 and $8C are the screen's columns in fours and its rows (the ROM writes $118 and $340
// into them, the kernel multiplies). The control register's parity bit and the video
// register's acknowledge are written from the Rev 3.3 v74 ROM and from traced runs (3.6).

public struct TMC {
    public static let videoIRQ: UInt32 = 0x0000_2000
    public static let nmiIRQ: UInt32 = 0x8000_0000
    public let systemControl1: UInt32
    public var displaySize: (width: Int, height: Int)?

    private var control: UInt32 = 0
    /// Bit 10 of the control register. The ROM's memory sizing ($01003EE8) sets it, writes and
    /// reads the bank and takes the bank for parity SIMMs if the bit is still set; its level 7
    /// routine ($01003FA2) clears the bit when a parity error comes. This board has no parity
    /// SIMMs, as its configuration memory says, so the ROM always finds the bit clear.
    private static let parityCheck: UInt32 = 0x0000_0400
    private var nmi: UInt8 = 0
    private var videoConfiguration: UInt8 = 0
    /// The retrace interrupt stands: bit 0 of the video register, and the board's line.
    private var retraceStanding = false
    private var horizontal = TMC.standardColumns
    private var vertical = TMC.standardRows
    private static let standardColumns: UInt32 = 1120 / 4
    private static let standardRows: UInt32 = 832

    public init(station: Bool, color: Bool) {
        systemControl1 = (station ? (color ? 0x5000 : 0x4000) : 0x8000) | 0x17
    }

    public static func register(_ address: UInt32) -> UInt32? {
        guard address >> 16 == 0x0220, !(0x0220_8000...0x0220_80FF).contains(address) else { return nil }
        return address & 0xFFFF
    }

    public func readByte(_ offset: UInt32) -> UInt8 {
        let word: UInt32
        switch offset {
        case 0...3: word = systemControl1
        case 16...19: word = control
        case 35: return nmi
        case 128: return videoConfiguration | (retraceStanding ? 1 : 0)
        case 136...139:
            word = displaySize.map { (horizontal & ~0xFFF) | UInt32($0.width / 4) } ?? horizontal
        case 140...143:
            word = displaySize.map { (vertical & ~0xFFF) | UInt32($0.height) } ?? vertical
        default: return 0
        }
        return UInt8(truncatingIfNeeded: word >> ((3 - (offset & 3)) * 8))
    }

    public mutating func writeByte(_ value: UInt8, offset: UInt32, interrupts: inout UInt32) {
        let shift = (3 - (offset & 3)) * 8
        let keep = ~(UInt32(0xFF) << shift)
        switch offset {
        case 16...19:
            control = ((control & keep) | UInt32(value) << shift) & ~Self.parityCheck
        case 35:
            nmi = value & 1
            interrupts = (interrupts & ~Self.nmiIRQ) | (nmi == 0 ? 0 : Self.nmiIRQ)
        case 128:
            // Bit 1 lets the retrace interrupt come, bit 2 is the display's. A 1 in bit 0
            // takes a standing interrupt back: the kernels write 5 for that, then 6. In the
            // traced starts nothing reads the register and no write with bit 0 clear comes
            // while an interrupt stands, so such a write is taken to leave it standing.
            videoConfiguration = value & 0xFE
            if value & 1 != 0 {
                retraceStanding = false
                interrupts &= ~Self.videoIRQ
            }
        case 136...139: horizontal = (horizontal & keep) | UInt32(value) << shift
        case 140...143: vertical = (vertical & keep) | UInt32(value) << shift
        default: break
        }
    }

    public mutating func videoRetrace(interrupts: inout UInt32) {
        guard videoConfiguration & 2 != 0 else { return }
        retraceStanding = true
        interrupts |= Self.videoIRQ
    }

    public mutating func reset() {
        control = 0
        nmi = 0
        videoConfiguration = 0
        retraceStanding = false
        horizontal = TMC.standardColumns
        vertical = TMC.standardRows
    }
}

