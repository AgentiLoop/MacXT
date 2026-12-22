// Which parts of main memory have changed since something last searched them, for the guest
// patches that look for the kernel or the shared library again and again (ProcessorName.swift,
// BoardClock.swift, LargerScreen.swift). From CLEANROOM_SPEC.md 3.11 and 3.13.
// Manual: none; no hardware has this.

/// Main memory's change counters as they stood after a search: the epoch, which moves when
/// anything may have changed, and the store counter of each page searched.
struct RAMSnapshot: Equatable {
    fileprivate let epoch: UInt32
    fileprivate let counts: [UInt32]
}

extension NeXTBus {
    /// The counters of the first `bytes` of main memory now.
    func ramSnapshot(bytes: Int) -> RAMSnapshot {
        RAMSnapshot(epoch: ramEpoch, counts: Array(UnsafeBufferPointer(start: ramPages.counts, count: bytes >> RAMPages.shift)))
    }

    /// The stretches of the first `bytes` of main memory that may have changed since `seen`, in
    /// order, neighbouring pages as one; all of them if nothing was seen or the epoch has moved.
    func ramChanged(since seen: RAMSnapshot?, bytes: Int) -> [Range<Int>] {
        guard let seen, seen.epoch == ramEpoch else { return [0..<bytes] }
        var ranges: [Range<Int>] = []
        for page in 0..<bytes >> RAMPages.shift where seen.counts[page] != ramPages[page] {
            let start = page << RAMPages.shift, end = (page + 1) << RAMPages.shift
            if let last = ranges.last, last.upperBound == start { ranges[ranges.count - 1] = last.lowerBound..<end }
            else { ranges.append(start..<end) }
        }
        return ranges
    }
}
