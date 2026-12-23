// The board's main and video memory: bytes at a fixed address, most significant byte first.
// From CLEANROOM_SPEC.md, sections 3.1 to 3.3.
// Manual: none; how a big-endian board answers accesses of one, two and four bytes.

/// Memory shared by every copy of the board that holds it. The address and the size lie in the
/// structure itself, so that an access costs one load and no look into the object that owns it.
struct BoardMemory {
    private final class Owner {
        let start: UnsafeMutableRawPointer
        init(_ start: UnsafeMutableRawPointer) { self.start = start }
        deinit { start.deallocate() }
    }

    private let owner: Owner
    let start: UnsafeMutableRawPointer
    let count: Int

    /// `count` bytes of zero.
    init(count: Int) {
        start = .allocate(byteCount: count, alignment: 16)
        start.initializeMemory(as: UInt8.self, repeating: 0, count: count)
        owner = Owner(start)
        self.count = count
    }

    var bytes: UnsafeMutableRawBufferPointer { UnsafeMutableRawBufferPointer(start: start, count: count) }

    /// `width` (1, 2 or 4) bytes; an access that runs past the end reads 0.
    @inline(__always) func read(_ index: Int, _ width: Int) -> UInt32 {
        guard index + width <= count else { return 0 }
        switch width {
        case 1: return UInt32(start.load(fromByteOffset: index, as: UInt8.self))
        case 2: return UInt32(UInt16(bigEndian: start.loadUnaligned(fromByteOffset: index, as: UInt16.self)))
        default: return UInt32(bigEndian: start.loadUnaligned(fromByteOffset: index, as: UInt32.self))
        }
    }

    /// Answers whether the bytes were stored: none are if the access runs past the end.
    @inline(__always) func write(_ value: UInt32, _ index: Int, _ width: Int) -> Bool {
        guard index + width <= count else { return false }
        switch width {
        case 1: start.storeBytes(of: UInt8(truncatingIfNeeded: value), toByteOffset: index, as: UInt8.self)
        case 2: start.storeBytes(of: UInt16(truncatingIfNeeded: value).bigEndian, toByteOffset: index, as: UInt16.self)
        default: start.storeBytes(of: value.bigEndian, toByteOffset: index, as: UInt32.self)
        }
        return true
    }
}
