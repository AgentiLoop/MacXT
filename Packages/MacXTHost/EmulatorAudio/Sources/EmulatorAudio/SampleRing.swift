// The samples waiting to be played, in memory that is made once. From CLEANROOM_II.md, 4.1 and
// the conversion of 4.2.
// Manual: none; Mac-side memory, no hardware modelled.

/// The last `capacity` samples of a stream, those that have been taken left out. Samples are
/// interleaved, left first; a frame is always the next two, wherever they came from.
///
/// Its two positions count from the beginning of the stream and only grow, so what is waiting
/// is their difference; only where a sample lies in memory goes round.
struct SampleRing {
    private let memory: UnsafeMutableBufferPointer<Int16>
    private var written = 0
    private var taken = 0

    /// Whoever makes it frees it.
    init(capacity: Int) {
        memory = .allocate(capacity: capacity)
        memory.initialize(repeating: 0)
    }

    func free() { memory.deallocate() }

    var count: Int { written - taken }

    /// The waiting samples from `offset` on, `size` of them, in the one or two pieces they lie in.
    private func pieces(_ offset: Int, _ size: Int) -> (UnsafeMutableBufferPointer<Int16>, UnsafeMutableBufferPointer<Int16>) {
        let start = (taken + offset) % memory.count, first = min(size, memory.count - start)
        return (.init(rebasing: memory[start..<start + first]), .init(rebasing: memory[0..<size - first]))
    }

    /// Answers how many samples were lost, waiting ones and new ones, for want of room.
    mutating func append(_ samples: UnsafeBufferPointer<Int16>) -> Int {
        let kept = samples.suffix(memory.count), lost = max(0, count + samples.count - memory.count)
        written += samples.count
        taken = max(taken, written - memory.count)
        guard !kept.isEmpty else { return 0 }
        let (first, second) = pieces(count - kept.count, kept.count)
        _ = first.update(fromContentsOf: kept.prefix(first.count))
        _ = second.update(fromContentsOf: kept.dropFirst(first.count))
        return lost
    }

    mutating func take(atMost most: Int) -> [Int16] {
        let size = min(most, count)
        guard size > 0 else { return [] }
        let (first, second) = pieces(0, size)
        defer { taken += size }
        return [Int16](unsafeUninitializedCapacity: size) { target, count in
            _ = target.initialize(fromContentsOf: first)
            _ = UnsafeMutableBufferPointer(rebasing: target[first.count...]).initialize(fromContentsOf: second)
            count = size
        }
    }

    mutating func drop(frames: Int) { taken += frames * 2 }

    /// Takes `frames` frames, no more than are waiting, as numbers from -1 to 1: a channel to
    /// each side, or both mixed.
    mutating func play(frames: Int, left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?) {
        let (first, second) = pieces(0, frames * 2)
        defer { taken += frames * 2 }
        let whole = first.count / 2
        Self.convert(first.baseAddress!, whole, left, right)
        guard whole < frames else { return }
        // After an odd number of samples a frame can lie half at the end and half at the start.
        let split = first.count % 2
        if split == 1 {
            withUnsafeTemporaryAllocation(of: Int16.self, capacity: 2) { frame in
                frame.initialize(repeating: first[whole * 2])
                frame[1] = second[0]
                Self.convert(frame.baseAddress!, 1, left + whole, right.map { $0 + whole })
            }
        }
        let done = whole + split
        Self.convert(second.baseAddress! + split, frames - done, left + done, right.map { $0 + done })
    }

    /// One loop for each case, without a question in it, so that the compiler does several at once.
    private static func convert(_ samples: UnsafePointer<Int16>, _ frames: Int, _ left: UnsafeMutablePointer<Float>,
                                _ right: UnsafeMutablePointer<Float>?) {
        let unit: Float = 1 / 32768
        if let right {
            for frame in 0..<frames {
                left[frame] = Float(samples[frame * 2]) * unit
                right[frame] = Float(samples[frame * 2 + 1]) * unit
            }
        } else {
            for frame in 0..<frames { left[frame] = (Float(samples[frame * 2]) * unit + Float(samples[frame * 2 + 1]) * unit) / 2 }
        }
    }
}
