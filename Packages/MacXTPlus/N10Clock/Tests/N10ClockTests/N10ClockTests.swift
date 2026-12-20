import Foundation
import I860
import NeXTdimension
import Testing
@testable import N10Clock

@Test func xrRunsAt33AndXPAt50() {
    #expect(N10Clock.megahertz(.n10) == 33)
    #expect(N10Clock.megahertz(.n11) == 50)
    #expect(N10Clock.name(.n10) == "i860 XR (33 MHz)")
    #expect(N10Clock.name(.n11) == "i860 XP (50 MHz)")
}

@Test func fitSetsTheBoardsClock() {
    let board = Dimension(rom: Data(repeating: 0, count: 128 * 1024))
    N10Clock.fit(board, model: .n11)
    #expect(board.instructionsPerMicrosecond == 50)
    #expect(board.cpu.model == .n11 && board.cpu.compilesTraces)
    N10Clock.fit(board, model: .n10)
    #expect(board.instructionsPerMicrosecond == 33)
    #expect(board.cpu.model == .n10 && board.cpu.compilesTraces)
}
