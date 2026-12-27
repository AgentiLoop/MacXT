// NeXTdimension setup belongs to the composition layer, not the clock-label package.
import N11Clock
import NeXTdimension

public extension N11Clock {
    /// Select XP and preserve the host-selected scheduler rate across RESET.
    static func fit(_ board: Dimension) {
        board.cpu.reset(model: .n11)
        board.cpu.compilesTraces = true
    }
}
