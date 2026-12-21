// Register model from CLEANROOM_SPEC.md. F3/F4 remain unverified hardware assumptions.

public struct TMC {
    public static let videoIRQ: UInt32 = 0x0000_2000
    public static let nmiIRQ: UInt32 = 0x8000_0000
    public let systemControl1: UInt32
    public var displaySize: (width: Int, height: Int)?

    private var control = [UInt8](repeating: 0, count: 4)
    // Compatibility readback, not an independently established parity-field definition.
    private static let controlWritable: [UInt8] = [0xFF, 0xFF, 0xFB, 0xFF]
    private var nmi: UInt8 = 0
    private var videoConfiguration: UInt8 = 0
    private var retracePending = false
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
        case 16...19: return control[Int(offset - 16)]
        case 35: return nmi
        case 128: return videoConfiguration | (retracePending ? 1 : 0)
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
            let lane = Int(offset - 16)
            control[lane] = value & Self.controlWritable[lane]
        case 35:
            nmi = value & 1
            interrupts = (interrupts & ~Self.nmiIRQ) | (nmi == 0 ? 0 : Self.nmiIRQ)
        case 128:
            // Configuration, readback pending, and the board IRQ are separate state.
            // Preserve the documented compatibility transition even for a zero ACK.
            videoConfiguration = (value >> 1) << 1
            retracePending = false
            if value & 1 != 0 { interrupts &= ~Self.videoIRQ }
        case 136...139: horizontal = (horizontal & keep) | UInt32(value) << shift
        case 140...143: vertical = (vertical & keep) | UInt32(value) << shift
        default: break
        }
    }

    public mutating func videoRetrace(interrupts: inout UInt32) {
        guard videoConfiguration & 2 != 0 else { return }
        retracePending = true
        interrupts |= Self.videoIRQ
    }

    public mutating func reset() {
        control = [UInt8](repeating: 0, count: 4)
        nmi = 0
        videoConfiguration = 0
        retracePending = false
        horizontal = TMC.standardColumns
        vertical = TMC.standardRows
    }
}

