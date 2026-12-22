// Bytes on a line of one bit, the most significant first. Manual: Motorola MC68HC68T1/D data sheet,
// p. 18 (serial protocol). CLEANROOM_II.md, 4.1.

/// A byte coming in. A 1 goes ahead of its bits, and when that has reached bit 8 the byte is whole.
struct IncomingByte {
    private var bits: UInt16 = 1

    /// The byte, if this bit is its last; the next one then starts.
    mutating func take(_ bit: Bool) -> UInt8? {
        bits = bits << 1 | (bit ? 1 : 0)
        guard bits & 0x100 != 0 else { return nil }
        defer { bits = 1 }
        return UInt8(truncatingIfNeeded: bits)
    }
}

/// A byte going out from bit 8. A 1 follows its bits, and when that alone is left the byte has gone.
struct OutgoingByte {
    private var bits: UInt16

    init(_ byte: UInt8) { bits = UInt16(byte) << 1 | 1 }

    var isGone: Bool { bits == 0x100 }

    mutating func give() -> Bool {
        defer { bits = bits << 1 & 0x1FF }
        return bits & 0x100 != 0
    }
}
