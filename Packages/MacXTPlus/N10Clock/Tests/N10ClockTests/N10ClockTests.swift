import Foundation
import I860
import NeXTdimension
import Testing
@testable import N10Clock

@Test func xrRunsAt50AndXPAt66() {
    #expect(N10Clock.megahertz(.n10) == 50)
    #expect(N10Clock.megahertz(.n11) == 66)
    #expect(N10Clock.name(.n10) == "i860 XR (50 MHz)")
    #expect(N10Clock.name(.n11) == "i860 XP (66 MHz)")
}

@Test func fitSetsTheBoardsClock() {
    let board = Dimension(rom: Data(repeating: 0, count: 128 * 1024))
    N10Clock.fit(board, model: .n11)
    #expect(board.instructionsPerMicrosecond == 66)
    N10Clock.fit(board, model: .n10)
    #expect(board.instructionsPerMicrosecond == 50)
}
