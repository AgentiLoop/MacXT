// The speed the guest's kernel reports: NeXTBus's entry point into GuestPatches' BoardClock
// (MacXTPlus).

import GuestPatches

extension NeXTBus {
    /// The real boards ran at 25 MHz, Turbo boards at 33 MHz; a kernel that has stored that
    /// speed is made to report the speed MacXT runs. Main memory is written only when there
    /// is something to change, so asking again leaves compiled code as it is.
    mutating func reportBoardClock() {
        let running = Self.cpuFrequencyMHz(turbo: turbo)
        guard let change = ram.withUnsafeBytes({
            BoardClock.change(in: $0, ramBase: Self.ramBase, board: turbo ? 33 : 25, running: running, reported: boardClock)
        }) else { return }
        for offset in change.bytes { ram[offset] = change.megahertz }
        boardClock = change.slot
    }
}
