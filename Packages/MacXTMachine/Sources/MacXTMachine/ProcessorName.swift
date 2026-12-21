// The processor name the guest shows: NeXTBus's entry point into GuestPatches' ProcessorName
// (MacXTPlus), used when the machine runs the MC68060 core.
// Manual: none ([compat]); see GuestPatches/ProcessorName.swift.

import GuestPatches

extension NeXTBus {
    /// Changes every 68040 name in the guest's shared library text to 68060. Main memory is
    /// written only where a name is still 68040. After the first search of all of RAM, only
    /// the pages stored to since are searched again: the library can be read into RAM more
    /// than once (another copy found later, a page dropped and read back, a reboot), and
    /// every copy has to be changed, not just the first one found.
    mutating func reportMC68060Name() {
        let pages = ramBytes.count >> RAMPages.shift
        let counts = (0..<pages).map { ramPages[$0] }
        var ranges = [0..<ramBytes.count]
        if let seen = processorNameScanned, seen.epoch == ramEpoch {
            ranges = []
            for page in 0..<pages where seen.counts[page] != counts[page] {
                // Widened by a table's length on each side: a name can straddle pages.
                let span = max(0, page << RAMPages.shift - 64)..<min(ramBytes.count, (page + 1) << RAMPages.shift + 64)
                if let last = ranges.last, last.upperBound >= span.lowerBound { ranges[ranges.count - 1] = last.lowerBound..<span.upperBound }
                else { ranges.append(span) }
            }
            if ranges.isEmpty { return }
        }
        let digits = ramBytes.withUnsafeBytes { all in
            var found = Set<Int>()
            for bank in 0..<4 {
                let start = bank * ramBanks.windowBytes
                let end = start + (ramBanks.megabytes[bank] << 20)
                for range in ranges {
                    let lower = max(start, range.lowerBound), upper = min(end, range.upperBound)
                    guard lower < upper else { continue }
                    let bytes = UnsafeRawBufferPointer(rebasing: all[lower..<upper])
                    found.formUnion(ProcessorName.digits(in: bytes).map { $0 + lower })
                }
                guard end > start else { continue }
                // A table can cross an internal mirror or the boundary to the next bank.
                // All internal mirrors have the same bytes, so inspect just the first.
                var boundaries = [start + ramBanks.windowBytes]
                if end < boundaries[0] { boundaries.append(end) }
                for boundary in boundaries {
                    let offsets = (boundary - 64..<boundary + 64).compactMap { ramBanks.index(offset: $0) }
                    guard offsets.count == 128 else { continue }
                    let bytes = offsets.map { all[$0] }
                    bytes.withUnsafeBytes { view in
                        found.formUnion(ProcessorName.digits(in: view).map { offsets[$0] })
                    }
                }
            }
            return found.sorted()
        }
        _ = patchRAM { ram in
            for offset in digits { ram[offset] = ProcessorName.replacement }
            return !digits.isEmpty
        }
        processorNameScanned = (ramEpoch, counts)
        let unchanged = processorNameDigits.filter { offset in
            guard ramBytes[offset] == ProcessorName.replacement else { return false }
            var following = [offset + 1]
            let bank = offset / ramBanks.windowBytes
            if offset + 1 == bank * ramBanks.windowBytes + (ramBanks.megabytes[bank] << 20) {
                following.append((bank + 1) * ramBanks.windowBytes)
            }
            return following.contains { next in
                guard let index = ramBanks.index(offset: next) else { return false }
                return ramBytes[index] == UInt8(ascii: "0")
            }
        }
        processorNameDigits = Array(Set(unchanged + digits)).sorted()
    }
}
