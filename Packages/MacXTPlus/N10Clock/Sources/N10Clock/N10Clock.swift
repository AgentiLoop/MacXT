// XP-only NeXTdimension clock labels and compatibility setup.
// MacXTMachine selects 25/33 MHz for the 68040 and 50/66 MHz for the 68060,
// using the Turbo rate where selected. These are scheduler budgets, not cycle-accurate timing.

import I860
import NeXTdimension

public enum N10Clock {
    /// Legacy model-only callers have no host CPU configuration; retain the standalone 50 MHz default.
    public static func megahertz(_ model: I860Model) -> Int { 50 }

    public static func name(_ model: I860Model) -> String { name(megahertz: megahertz(model)) }

    public static func name(megahertz: Int) -> String { "i860 XP (\(megahertz) MHz)" }

    /// Legacy model arguments select XP. Preserve the host-selected scheduler rate across RESET.
    public static func fit(_ board: Dimension, model: I860Model) {
        board.cpu.reset(model: .n11)
        board.cpu.compilesTraces = true
    }
}
