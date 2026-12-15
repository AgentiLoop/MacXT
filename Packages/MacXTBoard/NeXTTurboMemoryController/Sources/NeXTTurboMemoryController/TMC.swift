// Turbo memory controller (TMC) register page at $0220xxxx, written from CLEANROOM_SPEC.md.
// It holds the board identity word, a memory control word, the NMI latch, the video
// control byte with the retrace interrupt, and the two video timing words whose display
// counts tell NeXTSTEP the screen size.

public struct TMC {
    public static let videoInterrupt: UInt32 = 0x0000_2000
    public static let nmiInterrupt: UInt32 = 0x8000_0000

    public let systemControl1: UInt32
    /// Screen size reported through the timing registers instead of 1120 × 832.
    public var displaySize: (width: Int, height: Int)?

    // Timing words: front porch << 25 | sync << 19 | back porch << 12 | display count.
    private static let initialControl: UInt32 = 0x0D17_038F
    private static let initialHorizontal: UInt32 = 0x18 << 25 | 0x20 << 19 | 0x48 << 12 | 0x118
    private static let initialVertical: UInt32 = 0x08 << 25 | 0x08 << 19 | 0x30 << 12 | 0x340

    private var control = TMC.initialControl
    private var nmi: UInt8 = 0
    private var videoControl: UInt8 = 0
    private var horizontal = TMC.initialHorizontal
    private var vertical = TMC.initialVertical

    public init(station: Bool, color: Bool) {
        if !station {
            systemControl1 = 0x0FFF_8FDF
        } else if color {
            systemControl1 = 0xFFFF_5FDF
        } else {
            systemControl1 = 0xFFFF_4FDF
        }
    }

    /// Offset within the page, or nil outside it. Page $022080xx is the ADB controller's.
    public static func register(_ address: UInt32) -> UInt32? {
        guard address >> 16 == 0x0220, address & 0xFF00 != 0x8000 else { return nil }
        return address & 0xFFFF
    }

    public func readByte(_ offset: UInt32) -> UInt8 {
        switch offset {
        case 0...3: return byte(of: systemControl1, at: offset)
        case 16...19: return byte(of: control, at: offset)
        case 35: return nmi
        case 128: return videoControl
        case 136...139:
            guard let size = displaySize else { return byte(of: horizontal, at: offset) }
            return byte(of: horizontal & ~0xFFF | UInt32(size.width / 4), at: offset)
        case 140...143:
            guard let size = displaySize else { return byte(of: vertical, at: offset) }
            return byte(of: vertical & ~0xFFF | UInt32(size.height), at: offset)
        default: return 0
        }
    }

    public mutating func writeByte(_ value: UInt8, offset: UInt32, interrupts: inout UInt32) {
        switch offset {
        case 18:
            setByte(&control, value & ~0x04, at: offset) // no parity memory
        case 16, 17, 19:
            setByte(&control, value, at: offset)
        case 35:
            nmi = value & 1
            if nmi == 1 {
                interrupts |= TMC.nmiInterrupt
            } else {
                interrupts &= ~TMC.nmiInterrupt
            }
        case 128:
            videoControl = value & ~1
            if value & 1 != 0 { interrupts &= ~TMC.videoInterrupt }
        case 136...139:
            setByte(&horizontal, value, at: offset)
        case 140...143:
            setByte(&vertical, value, at: offset)
        default:
            break
        }
    }

    /// Start of vertical retrace: latch the pending bit and raise the line if enabled.
    public mutating func videoRetrace(interrupts: inout UInt32) {
        guard videoControl & 2 != 0 else { return }
        videoControl |= 1
        interrupts |= TMC.videoInterrupt
    }

    public mutating func reset() {
        control = TMC.initialControl
        nmi = 0
        videoControl = 0
        horizontal = TMC.initialHorizontal
        vertical = TMC.initialVertical
    }

    /// Big-endian byte `offset & 3` of a four-byte register.
    private func byte(of word: UInt32, at offset: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: word >> ((3 - (offset & 3)) * 8))
    }

    private func setByte(_ word: inout UInt32, _ value: UInt8, at offset: UInt32) {
        let shift = (3 - (offset & 3)) * 8
        word = word & ~(0xFF << shift) | UInt32(value) << shift
    }
}
