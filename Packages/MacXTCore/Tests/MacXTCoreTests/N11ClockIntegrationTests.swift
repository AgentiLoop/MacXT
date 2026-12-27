import Foundation
import i860Xp
import NeXTdimension
import N11Clock
import Testing
@testable import MacXTCore

@Test(arguments: [25, 33, 50, 66]) func fitPreservesTheHostClock(megahertz: Int) {
    let board = Dimension(rom: Data(repeating: 0, count: 128 * 1024))
    board.instructionsPerMicrosecond = megahertz
    N11Clock.fit(board)
    #expect(board.instructionsPerMicrosecond == megahertz)
    #expect(board.cpu.model == .n11 && board.cpu.compilesTraces)
    #expect(N11Clock.name(megahertz: megahertz) == "i860 XP (\(megahertz) MHz)")
    board.reset()
    #expect(board.instructionsPerMicrosecond == megahertz)
    #expect(board.cpu.model == .n11 && board.cpu.compilesTraces)
    board.board.resetRequested = true
    board.run(instructions: 0)
    #expect(!board.board.resetRequested)
    #expect(board.instructionsPerMicrosecond == megahertz && board.cpu.model == .n11)
}
