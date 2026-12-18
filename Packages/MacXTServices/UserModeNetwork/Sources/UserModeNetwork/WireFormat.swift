// Bytes, words and longs of a packet, and the Internet checksum. From CLEANROOM_II.md,
// section 2.
// Manual: RFC 1071 (the Internet checksum).
import Foundation

extension UserNetwork {
    // MARK: Wire helpers

    static func bytes(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(truncatingIfNeeded: value)] }
    static func bytes(_ value: UInt32) -> [UInt8] { bytes(UInt16(value >> 16)) + bytes(UInt16(truncatingIfNeeded: value)) }

    /// Big-endian fields at offsets from the start of the slice.
    static func word(_ data: ArraySlice<UInt8>, _ offset: Int) -> UInt16 {
        let at = data.startIndex + offset
        return UInt16(data[at]) << 8 | UInt16(data[at + 1])
    }

    static func long(_ data: ArraySlice<UInt8>, _ offset: Int) -> UInt32 {
        UInt32(word(data, offset)) << 16 | UInt32(word(data, offset + 2))
    }

    /// The Internet checksum of `data` added onto `initial`.
    static func checksum<Bytes: Sequence>(_ data: Bytes, sum initial: UInt32 = 0) -> UInt16 where Bytes.Element == UInt8 {
        // Arrays and slices: whole 16-bit words straight from memory into a wide sum, which
        // the compiler vectorizes; the end-around carries are folded in once at the end.
        if let fast = data.withContiguousStorageIfAvailable({ bytes -> UInt16 in
            let raw = UnsafeRawBufferPointer(bytes)
            var wide = UInt64(initial)
            let pairs = raw.count / 2
            for i in 0..<pairs { wide &+= UInt64(UInt16(bigEndian: raw.loadUnaligned(fromByteOffset: 2 * i, as: UInt16.self))) }
            if raw.count & 1 == 1 { wide &+= UInt64(raw[raw.count - 1]) << 8 }
            while wide > 0xFFFF { wide = (wide & 0xFFFF) + (wide >> 16) }
            return ~UInt16(wide)
        }) {
            return fast
        }
        var sum = (initial & 0xFFFF) + (initial >> 16)
        var iterator = data.makeIterator()
        while let high = iterator.next() {
            let word = UInt32(high) << 8 | UInt32(iterator.next() ?? 0)
            sum += word
            // Bound the accumulator after every word, regardless of sequence length.
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        return ~UInt16(sum)
    }

    static func pseudoSum(_ source: UInt32, _ destination: UInt32, _ proto: UInt8, _ length: Int) -> UInt32 {
        // Summed directly: no array is built for every packet.
        (source >> 16) + (source & 0xFFFF) + (destination >> 16) + (destination & 0xFFFF) + UInt32(proto) + UInt32(length)
    }

    static func isLocal(_ address: UInt32) -> Bool { address & mask == network || address == 0xFFFF_FFFF }

    static func put(_ value: UInt16, into data: inout [UInt8], at offset: Int) {
        data.replaceSubrange(offset..<offset + 2, with: bytes(value))
    }
}
