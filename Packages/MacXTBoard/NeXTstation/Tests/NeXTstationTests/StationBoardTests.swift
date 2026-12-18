import Testing
import NeXTBoardFacts
import NeXTstation

@Test func theNeXTstationColorsFacts() {
    let color = StationBoard.facts(turbo: false)
    #expect(color.boardName == "NeXTstation Color" && color.color && !color.turbo && color.boardMHz == 25)
    #expect(color.mainMemoryBytes == 32 << 20 && color.videoMemoryBytes == 2 << 20)
    #expect(color.videoAddress == 0x2C00_0000 && color.videoWindowBytes == 0x0100_0000 && color.standardRowPixels == 1152)
    #expect(!color.blendsWrites && !color.hasNextBusSlots && !color.chipInBoardSpace)
    #expect(color.systemControl1 == 0x0001_3052 && color.scr2Reset == 0 && color.forcedMaskBits == 0)
    #expect(color.floppyRegister3 == 0x03 && color.floppyRegister6 == 0x41 && color.kmsRevision == 0)
    #expect(color.retraceSource == .colorVideo)
}

@Test func theNeXTstationTurboColorsFacts() {
    let turbo = StationBoard.facts(turbo: true)
    #expect(turbo.boardName == "NeXTstation Turbo Color" && turbo.color && turbo.turbo && turbo.boardMHz == 33)
    #expect(turbo.mainMemoryBytes == 128 << 20 && turbo.videoMemoryBytes == 2 << 20)
    #expect(turbo.videoAddress == 0x0C00_0000 && turbo.videoWindowBytes == 0x0100_0000 && turbo.standardRowPixels == 1120)
    #expect(!turbo.blendsWrites && !turbo.hasNextBusSlots && !turbo.chipInBoardSpace)
    #expect(turbo.systemControl1 == 0xF000_4000 && turbo.scr2Reset == 0x0000_1080 && turbo.forcedMaskBits == 0xC22E_7600)
    #expect(turbo.floppyRegister3 == 0x03 && turbo.floppyRegister6 == 0xC0 && turbo.kmsRevision == 1)
    #expect(turbo.retraceSource == .memoryController)
    #expect(turbo != StationBoard.facts(turbo: false))
}

@Test func colourRegistersOfTheNonTurboBoard() {
    for offset: UInt32 in 0..<4 {
        #expect(StationBoard.colorRegister(at: 0x0201_8100 + offset, turbo: false) == .dac(offset))
    }
    #expect(StationBoard.colorRegister(at: 0x0201_8180, turbo: false) == .videoByte(0))
    #expect(StationBoard.colorRegister(at: 0x0201_8190, turbo: false) == .videoByte(1))
    #expect(StationBoard.colorRegister(at: 0x0201_8198, turbo: false) == .videoByte(2))
    // Address bits 9 to 12 are not decoded: the registers repeat through the 8 KiB window.
    #expect(StationBoard.colorRegister(at: 0x0201_9F02, turbo: false) == .dac(2))
    #expect(StationBoard.colorRegister(at: 0x0201_8380, turbo: false) == .videoByte(0))
    // Nothing else in the window, and nothing outside it.
    for address: UInt32 in [0x0201_8000, 0x0201_8104, 0x0201_8181, 0x0201_8188, 0x0201_8199,
                            0x0201_7F00, 0x0201_A100, 0x0201_C000, 0] {
        #expect(StationBoard.colorRegister(at: address, turbo: false) == nil)
    }
}

@Test func colourRegistersOfTheTurboBoardAreTheRAMDACAlone() {
    for address: UInt32 in [0x0201_C000, 0x0201_C001, 0x0201_C002, 0x0201_C003, 0x0201_C107, 0x0201_DFFE] {
        #expect(StationBoard.colorRegister(at: address, turbo: true) == .dac(address & 3))
    }
    for address: UInt32 in [0x0201_BFFF, 0x0201_E000, 0x0201_8100, 0x0201_8180, 0] {
        #expect(StationBoard.colorRegister(at: address, turbo: true) == nil)
    }
}

@Test func videoMemoryHoldsTheStandardPicture() {
    for turbo in [false, true] {
        let facts = StationBoard.facts(turbo: turbo)
        let bytes = StationBoard.pictureBytes(rowPixels: facts.standardRowPixels, width: 1120, height: 832)
        #expect(bytes <= facts.videoMemoryBytes)
        #expect(bytes == (turbo ? 1120 * 832 * 2 : (831 * 1152 + 1120) * 2))
    }
    #expect(StationBoard.pictureBytes(rowPixels: 8, width: 5, height: 0) == 0)
}

@Test func twelveBitColourInBigEndianWordsEachLevelTimesSeventeen() {
    // Two rows four pixels apart, three shown; the low four bits of a word are not colour.
    let words: [UInt16] = [0xF000, 0x0F00, 0x00F0, 0xFFFF, 0x1230, 0xABCF, 0x000F, 0x0000]
    let video = words.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
    let expected: [UInt8] = [255, 0, 0, 255,  0, 255, 0, 255,  0, 0, 255, 255,
                             0x11, 0x22, 0x33, 255,  0xAA, 0xBB, 0xCC, 255,  0, 0, 0, 255]
    #expect(StationBoard.rgba(video: video, rowPixels: 4, width: 3, height: 2) == expected)
    // Bytes behind the picture are not read; an empty picture is empty.
    #expect(StationBoard.rgba(video: Array(video.prefix(14)), rowPixels: 4, width: 3, height: 2) == expected)
    #expect(StationBoard.rgba(video: [], rowPixels: 4, width: 3, height: 0).isEmpty)
}
