// Manual: none held: no NeXT manual for the TMC is held by the project; behaviour is in this
//   package's CLEANROOM_SPEC.md.

public struct TMC {
    public static let videoIRQ: UInt32 = 0x0000_2000
    public static let nmiIRQ: UInt32 = 0x8000_0000
    public let systemControl1: UInt32
    public var displaySize: (width: Int, height: Int)?

    private var memory: UInt32 = 0
    private var nmi: UInt8 = 0
    private var video: UInt8 = 0
    private var horizontal = TMC.standardColumns
    private var vertical = TMC.standardRows
    /// The MegaPixel Display's 1120 x 832 pixels as the two timing registers count them.
    private static let standardColumns: UInt32 = 1120 / 4
    private static let standardRows: UInt32 = 832

    public init(station: Bool, color: Bool) {
        // Board code in bits 15-12, memory code in bits 5-4, clock code in bits 2-0: the bits the
        // ROM and the kernel were seen to look at (CLEANROOM_SPEC.md, "Evidence"); the rest read 0.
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
        case 16...19: word = memory
        case 35: return nmi
        case 128: return video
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
            let byte = offset == 18 ? value & ~4 : value
            memory = (memory & keep) | UInt32(byte) << shift
        case 35:
            nmi = value & 1
            interrupts = (interrupts & ~Self.nmiIRQ) | (nmi == 0 ? 0 : Self.nmiIRQ)
        case 128:
            video = value & ~1
            if value & 1 != 0 { interrupts &= ~Self.videoIRQ }
        case 136...139: horizontal = (horizontal & keep) | UInt32(value) << shift
        case 140...143: vertical = (vertical & keep) | UInt32(value) << shift
        default: break
        }
    }

    public mutating func videoRetrace(interrupts: inout UInt32) {
        if video & 2 != 0 {
            video |= 1
            interrupts |= Self.videoIRQ
        }
    }

    public mutating func reset() {
        memory = 0
        nmi = 0
        video = 0
        horizontal = TMC.standardColumns
        vertical = TMC.standardRows
    }
}
