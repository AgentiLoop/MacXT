// The speed the guest's kernel reports: NeXTBus's entry point into GuestPatches' BoardClock
// (MacXTPlus). From CLEANROOM_SPEC.md 3.13 (when the machine asks) and
// Packages/MacXTPlus/GuestPatches/CLEANROOM_SPEC.md Part 3 (what is changed).
// Manual: none. It changes what NeXT's kernel has stored about its board, which is in no
//   manual the project holds ([compat]).

import GuestPatches

extension NeXTBus {
    /// The real boards ran at 25 MHz, Turbo boards at 33 MHz; a kernel that has stored that
    /// speed is made to report the speed MacXT runs. Main memory is written only when there
    /// is something to change, so asking again leaves compiled code as it is.
    mutating func reportBoardClock() {
        let running = Self.cpuFrequencyMHz(turbo: turbo)
        // A search that found nothing finds nothing again until a page of the area changes.
        let pages = min(ramBytes.count, 0x20_0000) >> RAMPages.shift
        let counts = (0..<pages).map { ramPages[$0] }
        if let seen = clockScanned, seen.epoch == ramEpoch, seen.counts == counts { return }
        guard let change = ram.withUnsafeBytes({
            BoardClock.change(in: $0, ramBase: Self.ramBase, board: facts.boardMHz, running: running, reported: boardClock)
        }) else { clockScanned = (ramEpoch, counts); return }
        clockScanned = nil
        for offset in change.bytes { ram[offset] = change.megahertz }
        boardClock = change.slot
    }
}
