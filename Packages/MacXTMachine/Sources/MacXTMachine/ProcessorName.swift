// The processor name the guest shows: NeXTBus's entry point into GuestPatches' ProcessorName
// (MacXTPlus), used when the machine runs the MC68060 core.
// Manual: none ([compat]); see GuestPatches/ProcessorName.swift.

import GuestPatches

extension NeXTBus {
    /// Changes every 68040 name in the guest's shared library text to 68060. Main memory is
    /// written only where a name is still 68040. Once both tables are changed, only their two
    /// places are checked; all of RAM is searched again only if one of them changed (the page
    /// was dropped and read back from disk, or the guest rebooted).
    mutating func reportMC68060Name() {
        if processorNameDigits.count >= ProcessorName.tableCount,
           ram.withUnsafeBytes({ ProcessorName.stillChanged(processorNameDigits, in: $0) }) { return }
        // A search that found nothing finds nothing again until a page of RAM changes.
        let counts = (0..<(ramBytes.count >> RAMPages.shift)).map { ramPages[$0] }
        if let seen = processorNameScanned, seen.epoch == ramEpoch, seen.counts == counts { return }
        let digits = ram.withUnsafeBytes { ProcessorName.digits(in: $0) }
        processorNameScanned = digits.isEmpty ? (ramEpoch, counts) : nil
        for offset in digits { ram[offset] = ProcessorName.replacement }
        let unchanged = processorNameDigits.filter { offset in
            ram.withUnsafeBytes { ProcessorName.stillChanged([offset], in: $0) } }
        processorNameDigits = Array(Set(unchanged + digits)).sorted()
    }
}
