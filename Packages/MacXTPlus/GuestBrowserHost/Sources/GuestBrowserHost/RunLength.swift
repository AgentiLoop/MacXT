// The run-length coding of pictures for the guest. From CLEANROOM_II.md, section 4.6 ("runLength").
// Manual: none; the guest's WebBrowser and its protocol are MacXT's own.

/// Data as units of 1, 2, 4 or more bytes, and where a unit equals the next one: a bit each, so
/// that the end of a run or of a stretch without one is found 64 units at a time.
struct RunLength {
    static let longestRun = 129, longestLiteral = 128

    private let data: UnsafeRawBufferPointer
    private let unit: Int
    private let units: Int
    /// Bit n: unit n equals unit n + 1. There is one word more than are needed, of zeros.
    private var repeats: [UInt64]

    init(_ data: UnsafeRawBufferPointer, unit: Int) {
        (self.data, self.unit) = (data, unit)
        units = data.count / unit
        repeats = [UInt64](repeating: 0, count: units / 64 + 2)
        guard units > 1 else { return }
        switch unit {
        case 1: compare(UInt8.self)
        case 2: compare(UInt16.self)
        case 4: compare(UInt32.self)
        case 8: compare(UInt64.self)
        case 16: compare(SIMD2<UInt64>.self)
        default:
            for index in 0..<units - 1 where (0..<unit).allSatisfy({ data[index * unit + $0] == data[(index + 1) * unit + $0] }) {
                repeats[index / 64] |= 1 << UInt64(index % 64)
            }
        }
    }

    @inline(__always) private mutating func compare<Unit: Equatable & BitwiseCopyable>(_ type: Unit.Type) {
        let bytes = data.baseAddress!, size = MemoryLayout<Unit>.size, last = units - 1
        // 64 answers as bytes of 0 and 1, then their low bits gathered, eight by one multiplication.
        withUnsafeTemporaryAllocation(byteCount: 64, alignment: 8) { answers in
            for word in 0..<(last + 63) / 64 {
                let first = bytes + word * 64 * size, count = min(64, last - word * 64)
                if count < 64 { answers.initializeMemory(as: UInt8.self, repeating: 0) }
                for index in 0..<count {
                    let at = first + index * size
                    answers[index] = at.loadUnaligned(as: Unit.self) == (at + size).loadUnaligned(as: Unit.self) ? 1 : 0
                }
                var bits: UInt64 = 0
                for eight in 0..<8 {
                    let some = UInt64(littleEndian: answers.load(fromByteOffset: eight * 8, as: UInt64.self))
                    bits |= ((some &* 0x0102_0408_1020_4080) >> 56) << UInt64(eight * 8)
                }
                repeats[word] = bits
            }
        }
    }

    /// The first unit from `start` on that does not equal the next one.
    @inline(__always) private func runEnd(_ start: Int) -> Int {
        var word = start / 64
        var bits = ~repeats[word] & (~0 << UInt64(start % 64))
        while bits == 0 { word += 1; bits = ~repeats[word] }
        return word * 64 + bits.trailingZeroBitCount
    }

    /// The first unit from `start` on, before `limit`, that begins three equal ones; else `limit`.
    @inline(__always) private func nextRun(_ start: Int, before limit: Int) -> Int {
        var word = start / 64, mask: UInt64 = ~0 << UInt64(start % 64)
        while word * 64 < limit {
            let bits = repeats[word] & (repeats[word] >> 1 | repeats[word + 1] << 63) & mask
            if bits != 0 { return min(limit, word * 64 + bits.trailingZeroBitCount) }
            word += 1
            mask = ~0
        }
        return limit
    }

    /// Calls `body` for each piece of the coding: its first unit, how many units it stands for,
    /// and whether they are all the same.
    @inline(__always) private func pieces(_ body: (_ first: Int, _ count: Int, _ isRun: Bool) -> Void) {
        var at = 0
        while at < units {
            let run = min(Self.longestRun, runEnd(at) - at + 1)
            let count = run > 1 ? run : nextRun(at + 1, before: min(units, at + Self.longestLiteral)) - at
            body(at, count, run > 1)
            at += count
        }
    }

    /// How long the coding is.
    var codedCount: Int {
        var total = 0
        pieces { _, count, isRun in total += 1 + (isRun ? unit : count * unit) }
        return total
    }

    /// A count below 128 and as many units and one more; or 126 and the length of a run, and
    /// its unit. `total` is `codedCount`.
    func coded(count total: Int) -> [UInt8] {
        [UInt8](unsafeUninitializedCapacity: total) { output, written in
            let output = UnsafeMutableRawBufferPointer(output)
            pieces { first, count, isRun in
                output[written] = UInt8(isRun ? count + 126 : count - 1)
                let size = (isRun ? 1 : count) * unit
                output.baseAddress!.advanced(by: written + 1).copyMemory(from: data.baseAddress! + first * unit, byteCount: size)
                written += 1 + size
            }
        }
    }
}
