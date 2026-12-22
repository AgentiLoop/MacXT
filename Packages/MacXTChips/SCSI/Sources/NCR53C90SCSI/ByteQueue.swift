// The chip's FIFO: sixteen bytes, first in, first out. Manual: NCR 53C90A/53C90B data manual,
// "FIFO Register" and "Status Register" bit 6. CLEANROOM_SPEC.md, 3.3.

/// A ring in one vector: bytes never move, and nothing is allocated.
struct ByteQueue {
    private var ring = SIMD16<UInt8>()
    private var head = 0
    private(set) var count = 0

    var isEmpty: Bool { count == 0 }

    /// False if the queue was full: then the byte has taken the place of the last one.
    mutating func push(_ byte: UInt8) -> Bool {
        let hasRoom = count < 16
        if hasRoom { count += 1 }
        ring[(head + count - 1) & 15] = byte
        return hasRoom
    }

    mutating func pop() -> UInt8? {
        guard count > 0 else { return nil }
        defer { head = (head + 1) & 15; count -= 1 }
        return ring[head]
    }

    mutating func empty() { count = 0 }

    mutating func popAll() -> [UInt8] {
        defer { empty() }
        return (0..<count).map { ring[(head + $0) & 15] }
    }
}
