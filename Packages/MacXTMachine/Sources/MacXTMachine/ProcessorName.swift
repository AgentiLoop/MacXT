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
            Set(ranges.flatMap { range in
                ProcessorName.digits(in: UnsafeRawBufferPointer(rebasing: all[range])).map { $0 + range.lowerBound }
            }).sorted()
        }
        _ = patchRAM { ram in
            for offset in digits { ram[offset] = ProcessorName.replacement }
            return !digits.isEmpty
        }
        processorNameScanned = (ramEpoch, counts)
        let unchanged = processorNameDigits.filter { offset in
            ramBytes.withUnsafeBytes { ProcessorName.stillChanged([offset], in: $0) } }
        processorNameDigits = Array(Set(unchanged + digits)).sorted()
    }
}
