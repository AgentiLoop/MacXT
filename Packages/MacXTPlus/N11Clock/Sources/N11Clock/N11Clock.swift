// XP-only NeXTdimension clock labels and setup.
// MacXTMachine selects 25/33 MHz for the 68040 and 50/66 MHz for the 68060,
// using the Turbo rate where selected. These are scheduler budgets, not cycle-accurate timing.

import i860Xp
import NeXTdimension

public enum N11Clock {
    public static func name(megahertz: Int) -> String { "i860 XP (\(megahertz) MHz)" }

    /// Select XP and preserve the host-selected scheduler rate across RESET.
    public static func fit(_ board: Dimension) {
        board.cpu.reset(model: .n11)
        board.cpu.compilesTraces = true
    }
}
