import Testing
import NeXTBoardFacts

private func sample(retrace: BoardFacts.RetraceSource = .videoDMA, window: UInt32? = nil) -> BoardFacts {
    BoardFacts(boardName: "Sample", color: false, turbo: true, boardMHz: 33,
               mainMemoryBytes: 1 << 20, videoMemoryBytes: 1 << 18, videoAddress: 0x0B00_0000, videoWindowBytes: window,
               standardRowPixels: 1152, blendsWrites: true, hasNextBusSlots: true, chipInBoardSpace: false,
               systemControl1: 0x1234_5678, scr2Reset: 0x0000_1080, forcedMaskBits: 0xC22E_7600,
               floppyRegister3: 3, floppyRegister6: 0x41, kmsRevision: 1, retraceSource: retrace)
}

@Test func factsKeepWhatTheyAreGivenAndCompareByValue() {
    let facts = sample()
    #expect(facts.boardName == "Sample" && !facts.color && facts.turbo && facts.boardMHz == 33)
    #expect(facts.mainMemoryBytes == 1 << 20 && facts.videoMemoryBytes == 1 << 18)
    #expect(facts.videoAddress == 0x0B00_0000 && facts.videoWindowBytes == nil && facts.standardRowPixels == 1152)
    #expect(facts.blendsWrites && facts.hasNextBusSlots && !facts.chipInBoardSpace)
    #expect(facts.systemControl1 == 0x1234_5678 && facts.scr2Reset == 0x1080 && facts.forcedMaskBits == 0xC22E_7600)
    #expect(facts.floppyRegister3 == 3 && facts.floppyRegister6 == 0x41 && facts.kmsRevision == 1)
    #expect(facts.retraceSource == .videoDMA)
    #expect(facts == sample())
    #expect(facts != sample(retrace: .memoryController) && facts != sample(window: 0x0100_0000))
}

@Test func shownPixelsEndAtTheLastPixelOfTheLastRow() {
    // Rows 1152 apart of which 1120 are shown: the last row is not padded.
    #expect(BoardFacts.shownPixels(rowPixels: 1152, width: 1120, height: 832) == 831 * 1152 + 1120)
    #expect(BoardFacts.shownPixels(rowPixels: 1120, width: 1120, height: 832) == 1120 * 832)
    #expect(BoardFacts.shownPixels(rowPixels: 1920, width: 1920, height: 1) == 1920)
    #expect(BoardFacts.shownPixels(rowPixels: 1152, width: 1120, height: 0) == 0)
}
