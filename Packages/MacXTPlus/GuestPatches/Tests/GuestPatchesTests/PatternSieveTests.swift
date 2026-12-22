import Testing
@testable import GuestPatches

/// Every place a pattern lies, found by looking at every byte.
private func everyPlace(_ patterns: [[UInt8]], in memory: [UInt8]) -> Set<[Int]> {
    var places = Set<[Int]>()
    for (index, pattern) in patterns.enumerated() where memory.count >= pattern.count {
        for start in 0...memory.count - pattern.count where memory[start..<start + pattern.count].elementsEqual(pattern) {
            places.insert([index, start])
        }
    }
    return places
}

/// The sieve looks at one word in `step` bytes, so what matters is where a pattern lies: every
/// alignment, both ends of memory, cut short by an end, one byte wrong, overlapping itself, and
/// two patterns that share words.
@Test func sieveFindsEveryPlaceExactlyOnce() {
    let sets: [[[UInt8]]] = [
        [[1, 2, 3, 4]],
        [Array(repeating: 7, count: 9)],
        [Array(1...8), Array(3...12), Array(1...7) + [99]],
        [Array("Motorola 68040".utf8), Array("MC680x0 68040 VAX".utf8)],
        [Array(repeating: 0, count: 20) + [1], Array(1...30)],
    ]
    for patterns in sets {
        let sieve = PatternSieve(patterns)
        #expect(sieve.step & (sieve.step - 1) == 0 && sieve.step + 3 <= patterns.map(\.count).min()!)
        for pattern in patterns {
            for start in -pattern.count...80 {
                for wrong in [nil, 0, pattern.count / 2, pattern.count - 1] {
                    var memory = [UInt8](repeating: start & 1 == 0 ? 0 : 7, count: 80)
                    for (index, byte) in pattern.enumerated() where memory.indices.contains(start + index) {
                        memory[start + index] = index == wrong ? byte ^ 0x40 : byte
                    }
                    let expected = everyPlace(patterns, in: memory)
                    var found: [[Int]] = []
                    memory.withUnsafeBytes { sieve.search($0) { found.append([$0, $1]); return true } }
                    #expect(found.count == expected.count && Set(found) == expected)
                    #expect(memory.withUnsafeBytes { sieve.finds(in: $0) } == !expected.isEmpty)
                }
            }
        }
    }
    let nothing = UnsafeRawBufferPointer(start: nil, count: 0)
    #expect(!PatternSieve([[1, 2, 3, 4]]).finds(in: nothing))
    #expect(![1, 2, 3].withUnsafeBytes { PatternSieve([[1, 2, 3, 4]]).finds(in: UnsafeRawBufferPointer(rebasing: $0[..<3])) })
}
