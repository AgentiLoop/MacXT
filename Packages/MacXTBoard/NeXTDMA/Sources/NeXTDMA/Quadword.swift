// The quad longword the SCSI channel holds between a device and memory: NeXT's dma.h ends a
// buffer on one, and the channel writes memory one at a time. CLEANROOM_SPEC.md, 3.5.

/// Up to 16 bytes, first in, first out: a ring in one vector, so that holding a byte allocates
/// nothing and bytes never move once they are in. A full line, which nearly every one is, goes
/// to and from memory as the one vector.
struct Quadword {
    static let size = 16

    private var ring = SIMD16<UInt8>()
    private var head = 0
    private(set) var count = 0

    var isEmpty: Bool { count == 0 }

    mutating func empty() { (head, count) = (0, 0) }

    mutating func append(_ byte: UInt8) {
        precondition(count < Self.size)
        ring[(head + count) & 15] = byte
        count += 1
    }

    /// The first `added` of sixteen bytes a device gave at once.
    mutating func append(_ bytes: SIMD16<UInt8>, count added: Int) {
        if isEmpty {
            (ring, head, count) = (bytes, 0, added)
        } else {
            for index in 0..<added { append(bytes[index]) }
        }
    }

    mutating func dropFirst(_ dropped: Int) {
        precondition(dropped <= count)
        count -= dropped
        head = count == 0 ? 0 : (head + dropped) & 15
    }

    /// Hands the bytes over in order until one is refused, and drops those that were taken.
    mutating func giveOut(_ accept: (UInt8) -> Bool) {
        let bytes = ring, start = head, held = count
        var taken = 0
        while taken < held, accept(bytes[(start + taken) & 15]) { taken += 1 }
        dropFirst(taken)
    }

    /// Hands over all that is held at once, and drops what was taken.
    mutating func giveOut(_ accept: (SIMD16<UInt8>, Int) -> Int) {
        guard count > 0 else { return }
        if head != 0 {
            let old = ring
            for step in 0..<count { ring[step] = old[(head + step) & 15] }
            head = 0
        }
        dropFirst(accept(ring, count))
    }

    /// Zeros after the bytes held, up to `length`.
    mutating func pad(to length: Int) {
        while count < length { append(0) }
    }

    /// Lays the first `length` bytes down in `ram` and drops them.
    mutating func unload(_ length: Int, into ram: inout [UInt8], at index: Int) {
        if length == Self.size, head == 0 {
            precondition(index >= 0 && index + length <= ram.count)
            ram.withUnsafeMutableBytes { $0.storeBytes(of: ring, toByteOffset: index, as: SIMD16<UInt8>.self) }
        } else {
            for step in 0..<length { ram[index + step] = ring[(head + step) & 15] }
        }
        dropFirst(length)
    }

    mutating func load(_ length: Int, from ram: [UInt8], at index: Int) {
        if length == Self.size, isEmpty {
            precondition(index >= 0 && index + length <= ram.count)
            ring = ram.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: index, as: SIMD16<UInt8>.self) }
            (head, count) = (0, length)
        } else {
            for step in 0..<length { append(ram[index + step]) }
        }
    }
}
