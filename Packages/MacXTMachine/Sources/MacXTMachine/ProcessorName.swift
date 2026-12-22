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
        let changed = ramChanged(since: processorNameScanned, bytes: ramBytes.count)
        if changed.isEmpty { return }
        let digits = processorNamesToChange(in: changed)
        _ = patchRAM { ram in
            for offset in digits { ram[offset] = ProcessorName.replacement }
            return !digits.isEmpty
        }
        processorNameScanned = ramSnapshot(bytes: ramBytes.count)
        processorNameDigits = Set(processorNameDigits.filter(holdsChangedName)).union(digits).sorted()
    }

    /// More than a table's length: a name can lie across the edge of what is searched.
    private static let nameReach = 64

    /// Offsets of the digits to change in the populated parts of `ranges`, and across the seams
    /// where a bank's memory meets its own mirror or the next bank: there the guest sees a name
    /// whole whose halves lie apart in `ramBytes`. (A bank's mirrors all meet alike, so the
    /// first is enough.)
    private func processorNamesToChange(in ranges: [Range<Int>]) -> Set<Int> {
        let reach = Self.nameReach
        var found = Set<Int>()
        ramBytes.withUnsafeBytes { all in
            for (bank, megabytes) in ramBanks.megabytes.enumerated() where megabytes > 0 {
                let window = bank * ramBanks.windowBytes..<(bank + 1) * ramBanks.windowBytes
                let populated = window.lowerBound..<window.lowerBound + (megabytes << 20)
                for range in ranges {
                    let part = (range.lowerBound - reach..<range.upperBound + reach).clamped(to: populated)
                    found.formUnion(ProcessorName.digits(in: UnsafeRawBufferPointer(rebasing: all[part])).map { $0 + part.lowerBound })
                }
                for seam in Set([populated.upperBound, window.upperBound]) {
                    let offsets = (seam - reach..<seam + reach).compactMap { ramBanks.index(offset: $0) }
                    guard offsets.count == 2 * reach else { continue }
                    offsets.map { all[$0] }.withUnsafeBytes { found.formUnion(ProcessorName.digits(in: $0).map { offsets[$0] }) }
                }
            }
        }
        return found
    }

    /// Whether the name changed at `offset` is still there: a '6' and, where the guest sees the
    /// next byte (which at a bank's end may be in its mirror or in the next bank), the '0'.
    private func holdsChangedName(at offset: Int) -> Bool {
        guard ramBytes[offset] == ProcessorName.replacement else { return false }
        let bank = offset / ramBanks.windowBytes
        let populatedEnd = bank * ramBanks.windowBytes + (ramBanks.megabytes[bank] << 20)
        let following = offset + 1 == populatedEnd ? [offset + 1, (bank + 1) * ramBanks.windowBytes] : [offset + 1]
        return following.contains { ramBanks.index(offset: $0).map { ramBytes[$0] } == UInt8(ascii: "0") }
    }
}
