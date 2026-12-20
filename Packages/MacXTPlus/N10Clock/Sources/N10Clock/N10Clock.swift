// The NeXTdimension's i860 clock. The real board ran its i860 XR (N10) at 33 MHz, and MacXT runs
// it so; the XP (N11), which no NeXTdimension had, runs at 50 MHz. A machine that does not name
// a model gets the XR on the 25 MHz boards and the XP on the turbo ones.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003), Appendix C:
// one cycle per instruction or aligned pair, so a clock of N MHz is N instructions a microsecond.
// The two speeds are MacXT's own ([compat]); specified in this module's CLEANROOM_SPEC.md,
// Parts 2 and 3.

import I860
import NeXTdimension

public enum N10Clock {
    public static func megahertz(_ model: I860Model) -> Int { model == .n11 ? 50 : 33 }

    public static func name(_ model: I860Model) -> String {
        (model == .n11 ? "i860 XP" : "i860 XR") + " (\(megahertz(model)) MHz)"
    }

    /// Resets the board's processor as `model`, runs it at that model's clock and turns on
    /// native traces (compiled per model, so XR and XP each run their own).
    public static func fit(_ board: Dimension, model: I860Model) {
        board.cpu.reset(model: model)
        board.cpu.compilesTraces = true
        board.instructionsPerMicrosecond = megahertz(model)
    }
}
