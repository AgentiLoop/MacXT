// Write counters for main memory, for code compiled from it: a 4 KB page whose counter and
// the RAM epoch are as they were when a block was checked against memory still holds the
// same instructions, so the block's words need not be compared again.

/// One wrapping counter per 4 KB page of main memory, at a fixed address that compiled code
/// can read. Shared by copies of the bus that owns it.
final class RAMPages: @unchecked Sendable {
    static let shift = 12
    let count: Int
    let counts: UnsafeMutablePointer<UInt32>

    init(bytes: Int) {
        count = (bytes >> Self.shift) + 1
        counts = .allocate(capacity: count)
        counts.initialize(repeating: 0, count: count)
    }

    deinit { counts.deallocate() }

    /// A store of `width` bytes at RAM offset `index` (both pages, if it crosses one).
    @inline(__always) func wrote(_ index: Int, width: Int) {
        counts[index >> Self.shift] &+= 1
        counts[(index + width - 1) >> Self.shift] &+= 1
    }

    subscript(page: Int) -> UInt32 { counts[page] }
}
