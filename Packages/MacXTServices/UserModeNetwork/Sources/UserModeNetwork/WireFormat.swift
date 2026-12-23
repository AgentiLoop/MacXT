// Bytes, words and longs of a packet, read from what the guest sent and written into the frame
// that goes to it, and the Internet checksum. From CLEANROOM_II.md, section 2.
// Manual: RFC 791 (IP), RFC 1071 (the Internet checksum: section 2, any byte order and any
//   word size give the same sum).
import Foundation

/// A packet, or a part of one, by big-endian fields at offsets from its own start. Reading past
/// its end is a programming error and stops the program; whoever makes one checks its length.
struct Fields {
    let bytes: ArraySlice<UInt8>

    init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }
    init(_ bytes: [UInt8]) { self.bytes = bytes[...] }

    var count: Int { bytes.count }

    func byte(_ offset: Int) -> UInt8 { bytes[bytes.startIndex + offset] }
    func word(_ offset: Int) -> UInt16 { UInt16(byte(offset)) << 8 | UInt16(byte(offset + 1)) }
    func long(_ offset: Int) -> UInt32 { UInt32(word(offset)) << 16 | UInt32(word(offset + 2)) }

    subscript(_ range: Range<Int>) -> ArraySlice<UInt8> {
        bytes[bytes.startIndex + range.lowerBound..<bytes.startIndex + range.upperBound]
    }
    func from(_ offset: Int) -> ArraySlice<UInt8> { self[offset..<count] }
}

/// Writes a frame from front to back into the memory it will stay in.
struct FrameWriter {
    private let memory: UnsafeMutableRawBufferPointer
    private(set) var position = 0

    init(_ memory: UnsafeMutableRawBufferPointer) { self.memory = memory }

    mutating func byte(_ value: UInt8) {
        memory[position] = value
        position += 1
    }
    mutating func word(_ value: UInt16) {
        memory.storeBytes(of: value.bigEndian, toByteOffset: position, as: UInt16.self)
        position += 2
    }
    mutating func long(_ value: UInt32) {
        memory.storeBytes(of: value.bigEndian, toByteOffset: position, as: UInt32.self)
        position += 4
    }
    mutating func bytes<Bytes: Collection>(_ values: Bytes) where Bytes.Element == UInt8 {
        let count = values.count
        guard count > 0 else { return }
        UnsafeMutableRawBufferPointer(rebasing: memory[position..<position + count]).copyBytes(from: values)
        position += count
    }
    mutating func zeros(_ count: Int) {
        guard count > 0 else { return }
        UnsafeMutableRawBufferPointer(rebasing: memory[position..<position + count]).initializeMemory(as: UInt8.self, repeating: 0)
        position += count
    }

    /// The checksum of what was written from `start` on, put at `offset`, whose word was 0.
    func seal(from start: Int, at offset: Int, sum: UInt32 = 0, zeroAs zero: UInt16 = 0) {
        let checksum = Checksum.of(UnsafeRawBufferPointer(rebasing: memory[start..<position]), sum: sum)
        memory.storeBytes(of: (checksum == 0 ? zero : checksum).bigEndian, toByteOffset: offset, as: UInt16.self)
    }
}

/// The Internet checksum. It is a sum with end-around carry, so it may be made of words of
/// any size in the machine's own byte order, and turned round once at the end.
enum Checksum {
    static func of(_ bytes: UnsafeRawBufferPointer, sum initial: UInt32 = 0) -> UInt16 {
        var sum: UInt64 = 0
        let longs = bytes.count / 4
        for index in 0..<longs { sum &+= UInt64(bytes.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)) }
        var at = longs * 4
        if bytes.count - at >= 2 {
            sum &+= UInt64(bytes.loadUnaligned(fromByteOffset: at, as: UInt16.self))
            at += 2
        }
        if at < bytes.count { sum &+= UInt64(UInt16(bytes[at]).littleEndian) }  // the upper half of its word
        return ~fold(UInt64(UInt16(bigEndian: fold(sum))) + UInt64(initial))
    }

    static func fold(_ sum: UInt64) -> UInt16 {
        var sum = sum
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        return UInt16(sum)
    }

    /// The sum of the addresses, protocol and length that TCP and UDP checksums cover.
    static func pseudoHeader(_ source: UInt32, _ destination: UInt32, _ proto: UInt8, _ length: Int) -> UInt32 {
        (source >> 16) + (source & 0xFFFF) + (destination >> 16) + (destination & 0xFFFF) + UInt32(proto) + UInt32(length)
    }
}

extension UserNetwork {
    static func bytes(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(truncatingIfNeeded: value)] }
    static func bytes(_ value: UInt32) -> [UInt8] { bytes(UInt16(value >> 16)) + bytes(UInt16(truncatingIfNeeded: value)) }
    static func bytes(_ value: UInt64) -> [UInt8] { bytes(UInt32(value >> 32)) + bytes(UInt32(truncatingIfNeeded: value)) }

    /// The Internet checksum of `data` added onto `initial`.
    static func checksum<Bytes: Sequence>(_ data: Bytes, sum initial: UInt32 = 0) -> UInt16 where Bytes.Element == UInt8 {
        data.withContiguousStorageIfAvailable { Checksum.of(UnsafeRawBufferPointer($0), sum: initial) }
            ?? Array(data).withUnsafeBytes { Checksum.of($0, sum: initial) }
    }

    static func isLocal(_ address: UInt32) -> Bool { address & mask == network || address == 0xFFFF_FFFF }
}
