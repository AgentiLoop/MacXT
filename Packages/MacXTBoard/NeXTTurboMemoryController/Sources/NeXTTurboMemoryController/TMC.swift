// Clean-room turbo memory controller (TMC), written from CLEANROOM_SPEC.md only.

/// The four-byte registers, each named by the offset of its first (most significant) byte.
private enum Word: UInt32, CaseIterable {
    case identity = 0, control = 16, horizontal = 136, vertical = 140

    init?(covering offset: UInt32) {
        guard let word = Word.allCases.first(where: { (0..<4).contains(offset &- $0.rawValue) }) else { return nil }
        self = word
    }

    /// Slot of the word in `TMC.words`.
    var index: Int {
        switch self {
        case .identity: 0
        case .control: 1
        case .horizontal: 2
        case .vertical: 3
        }
    }

    /// Bit position of `offset`'s byte within the word, big-endian.
    func shift(for offset: UInt32) -> UInt32 { (3 - (offset - rawValue)) * 8 }

    var resetValue: UInt32 {
        switch self {
        case .identity: 0
        case .control: 0x0D17_038F
        case .horizontal: Timing(frontPorch: 0x18, sync: 0x20, backPorch: 0x48, display: 1120 / 4).packed
        case .vertical: Timing(frontPorch: 0x08, sync: 0x08, backPorch: 0x30, display: 832).packed
        }
    }
}

/// One direction of the video timing generator, as the registers pack it.
private struct Timing {
    var frontPorch, sync, backPorch, display: UInt32
    var packed: UInt32 { frontPorch << 25 | sync << 19 | backPorch << 12 | display }
}

/// Bits of the video control byte.
private enum Video {
    static let pending: UInt8 = 0x01
    static let retraceEnabled: UInt8 = 0x02
}

public struct TMC {
    public static let videoInterrupt: UInt32 = 0x0000_2000
    public static let nmiInterrupt: UInt32 = 0x8000_0000

    public let systemControl1: UInt32
    public var displaySize: (width: Int, height: Int)?

    /// Indexed by `Word.index`: a fixed array, no hashing and no optional to unwrap.
    private var words = [UInt32](repeating: 0, count: 4)
    private var nmi: UInt8 = 0
    private var video: UInt8 = 0

    public init(station: Bool, color: Bool) {
        let kind: UInt32 = !station ? 0x0000_8000 : color ? 0xF000_5000 : 0xF000_4000
        systemControl1 = 0x0FFF_0FDF | kind
        reset()
    }

    public static func register(_ address: UInt32) -> UInt32? {
        address >> 16 == 0x0220 && address & 0xFF00 != 0x8000 ? address & 0xFFFF : nil
    }

    public mutating func reset() {
        for word in Word.allCases { words[word.index] = word.resetValue }
        nmi = 0
        video = 0
    }

    private func visible(_ word: Word) -> UInt32 {
        switch (word, displaySize) {
        case (.identity, _): return systemControl1
        case (.horizontal, let size?): return words[word.index] & ~0xFFF | UInt32(size.width / 4)
        case (.vertical, let size?): return words[word.index] & ~0xFFF | UInt32(size.height)
        default: return words[word.index]
        }
    }

    public func readByte(_ offset: UInt32) -> UInt8 {
        if let word = Word(covering: offset) {
            return UInt8(truncatingIfNeeded: visible(word) >> word.shift(for: offset))
        }
        switch offset {
        case 35: return nmi
        case 128: return video
        default: return 0
        }
    }

    public mutating func writeByte(_ value: UInt8, offset: UInt32, interrupts: inout UInt32) {
        switch offset {
        case 35:
            nmi = value & 1
            interrupts = nmi != 0 ? interrupts | Self.nmiInterrupt : interrupts & ~Self.nmiInterrupt
        case 128:
            video = value & ~Video.pending
            if value & Video.pending != 0 { interrupts &= ~Self.videoInterrupt }
        default:
            guard let word = Word(covering: offset), word != .identity else { return }
            // No parity memory: that control bit never sticks.
            let byte = offset == 18 ? value & ~0x04 : value
            let shift = word.shift(for: offset)
            words[word.index] = words[word.index] & ~(0xFF << shift) | UInt32(byte) << shift
        }
    }

    public mutating func videoRetrace(interrupts: inout UInt32) {
        guard video & Video.retraceEnabled != 0 else { return }
        video |= Video.pending
        interrupts |= Self.videoInterrupt
    }
}
