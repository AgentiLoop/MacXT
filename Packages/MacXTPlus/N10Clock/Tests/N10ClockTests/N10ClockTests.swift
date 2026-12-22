import Foundation
import I860
import NeXTdimension
import Testing
@testable import N10Clock

@Test func legacyModelNamesSelectXP() {
    #expect(N10Clock.megahertz(.n10) == 50)
    #expect(N10Clock.megahertz(.n11) == 50)
    #expect(N10Clock.name(.n10) == "i860 XP (50 MHz)")
    #expect(N10Clock.name(.n11) == "i860 XP (50 MHz)")
}

@Test(arguments: [25, 33, 50, 66]) func fitPreservesTheHostClock(megahertz: Int) {
    let board = Dimension(rom: Data(repeating: 0, count: 128 * 1024))
    board.instructionsPerMicrosecond = megahertz
    for model in [I860Model.n11, .n10] {
        N10Clock.fit(board, model: model)
        #expect(board.instructionsPerMicrosecond == megahertz)
        #expect(board.cpu.model == .n11 && board.cpu.compilesTraces)
        #expect(N10Clock.name(megahertz: megahertz) == "i860 XP (\(megahertz) MHz)")
        board.reset()
        #expect(board.instructionsPerMicrosecond == megahertz)
        #expect(board.cpu.model == .n11 && board.cpu.compilesTraces)
        board.board.resetRequested = true
        board.run(instructions: 0)
        #expect(!board.board.resetRequested)
        #expect(board.instructionsPerMicrosecond == megahertz && board.cpu.model == .n11)
    }
}
