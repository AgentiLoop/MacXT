// The four bytes that end a frame on the wire: the CRC of IEEE 802.3, 3.2.8, least significant
// byte first. The boards hand them to the host with the frame. CLEANROOM_SPEC.md, 3.6.

/// Eight bytes a step, from eight tables of what a byte does to the remainder when 0 to 7 more
/// bytes follow it.
struct FrameCheck {
    private static let shared = FrameCheck()

    /// The tables one after the other, 256 entries each.
    private let tables: [UInt32]

    private init() {
        var tables = (0..<256).map { byte in
            (0..<8).reduce(UInt32(byte)) { remainder, _ in remainder & 1 != 0 ? remainder >> 1 ^ 0xEDB8_8320 : remainder >> 1 }
        }
        for index in 256..<(8 * 256) {
            let before = tables[index - 256]
            tables.append(before >> 8 ^ tables[Int(before & 0xFF)])
        }
        self.tables = tables
    }

    /// The frame as the receiver hands it on: padded with zeros to the 60 bytes the shortest has
    /// on the wire, and its check sequence after it.
    static func complete(_ frame: [UInt8]) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(max(60, frame.count) + 4)
        bytes += frame
        while bytes.count < 60 { bytes.append(0) }
        let sequence = shared.sequence(of: bytes)
        for shift: UInt32 in [0, 8, 16, 24] { bytes.append(UInt8(truncatingIfNeeded: sequence >> shift)) }
        return bytes
    }

    private func sequence(of bytes: [UInt8]) -> UInt32 {
        tables.withUnsafeBufferPointer { table in
            bytes.withUnsafeBytes { bytes in
                var remainder: UInt32 = 0xFFFF_FFFF
                var index = 0
                while index + 8 <= bytes.count {
                    let next = UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: index, as: UInt64.self)) ^ UInt64(remainder)
                    remainder = 0
                    for place in 0..<8 { remainder ^= table[(7 - place) << 8 | Int(next >> UInt64(8 * place) & 0xFF)] }
                    index += 8
                }
                while index < bytes.count {
                    remainder = remainder >> 8 ^ table[Int(UInt8(truncatingIfNeeded: remainder) ^ bytes[index])]
                    index += 1
                }
                return ~remainder
            }
        }
    }
}
