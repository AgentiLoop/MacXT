// Finding any of several byte patterns in memory in one pass that looks at a fraction of it.
// From this module's CLEANROOM_SPEC.md, Part 9.
// Manual: none; MacXT's own.

import Foundation

/// A pattern of n bytes, wherever it lies, covers a whole 4-byte word on every grid with a step
/// of up to n - 3 bytes. So it is enough to look at one word per step, and to know which words
/// the patterns have there: one of the first `step` words of one of them. All patterns are looked
/// for at once, and most words are dismissed by one table entry.
struct PatternSieve {
    private struct Word {
        let value: UInt32
        let pattern: Int
        /// Where in the pattern the word begins, 0 up to the step.
        let phase: Int
        /// The next word in the same slot, plus 1; 0 ends the chain.
        let next: UInt16
    }

    let patterns: [[UInt8]]
    /// Bytes from one inspected word to the next: a power of two.
    let step: Int
    private var words: [Word] = []
    /// The first word of each slot's chain, plus 1; 0 where no pattern has a word.
    private var slots = [UInt16](repeating: 0, count: 1 << slotBits)
    private static let slotBits = 12

    @inline(__always) private static func slot(_ word: UInt32) -> Int {
        Int(truncatingIfNeeded: (word &* 0x9E37_79B1) >> UInt32(32 - slotBits))
    }

    /// `patterns` of at least four bytes each.
    init(_ patterns: [[UInt8]]) {
        let room = (patterns.map(\.count).min() ?? 4) - 3
        precondition(room > 0, "a pattern needs a whole word")
        self.patterns = patterns
        step = 1 << (Int.bitWidth - 1 - room.leadingZeroBitCount)
        for (index, pattern) in patterns.enumerated() {
            for phase in 0..<step {
                let value = pattern.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: phase, as: UInt32.self) }
                let slot = Self.slot(value)
                words.append(Word(value: value, pattern: index, phase: phase, next: slots[slot]))
                slots[slot] = UInt16(words.count)
            }
        }
    }

    /// Every place in `memory` where a pattern lies, each once, in no particular order, until
    /// `found` answers false. Memory may be changed from inside `found` at that place only.
    func search(_ memory: UnsafeRawBufferPointer, found: (_ pattern: Int, _ offset: Int) -> Bool) {
        guard let base = memory.baseAddress, memory.count >= 4 else { return }
        slots.withUnsafeBufferPointer { slots in
            for at in stride(from: 0, through: memory.count - 4, by: step) {
                let value = base.loadUnaligned(fromByteOffset: at, as: UInt32.self)
                var link = Int(slots[Self.slot(value)])
                while link != 0 {
                    let word = words[link - 1]
                    link = Int(word.next)
                    guard word.value == value else { continue }
                    let pattern = patterns[word.pattern], start = at - word.phase
                    guard start >= 0, start + pattern.count <= memory.count,
                          memcmp(base + start, pattern, pattern.count) == 0 else { continue }
                    if !found(word.pattern, start) { return }
                }
            }
        }
    }

    /// Whether any of the patterns lies in `memory`.
    func finds(in memory: UnsafeRawBufferPointer) -> Bool {
        var any = false
        search(memory) { _, _ in any = true; return false }
        return any
    }
}
