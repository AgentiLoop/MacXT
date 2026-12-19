import Testing
import NeXTBoardFacts
import NeXTcube

@Test func theNeXTcubesFacts() {
    let cube = CubeBoard.facts(turbo: false)
    #expect(cube.boardName == "NeXTcube" && !cube.color && !cube.turbo && cube.boardMHz == 25)
    #expect(cube.mainMemoryBytes == 64 << 20 && cube.memoryCode == 0xFB6D && cube.videoMemoryBytes == 256 << 10)
    #expect(cube.videoAddress == 0x0B00_0000 && cube.videoWindowBytes == nil && cube.standardRowPixels == 1152)
    #expect(cube.blendsWrites && cube.hasNextBusSlots && cube.chipInBoardSpace)
    // CPUrev $20 (the 68040 cube) and ccms 2 (25 MHz); the ROM writes SCR2 itself.
    #expect(cube.systemControl1 == 0x0000_2002 && cube.scr2Reset == 0)
    #expect(cube.kmsRevision == 0)
    #expect(cube.retraceSource == .videoDMA)
}

@Test func theNeXTcubeTurbosFacts() {
    let turbo = CubeBoard.facts(turbo: true)
    #expect(turbo.boardName == "NeXTcube Turbo" && !turbo.color && turbo.turbo && turbo.boardMHz == 33)
    #expect(turbo.mainMemoryBytes == 128 << 20 && turbo.memoryCode == 0x0249 && turbo.videoMemoryBytes == 256 << 10)
    #expect(turbo.videoAddress == 0x0C00_0000 && turbo.videoWindowBytes == 0x0100_0000 && turbo.standardRowPixels == 1120)
    #expect(!turbo.blendsWrites && turbo.hasNextBusSlots && !turbo.chipInBoardSpace)
    // 4 in the type's place sends the ROM to the memory controller's register.
    #expect(turbo.systemControl1 == 0x0000_4000 && turbo.scr2Reset == 0)
    #expect(turbo.kmsRevision == 1)
    #expect(turbo.retraceSource == .memoryController)
    #expect(turbo != CubeBoard.facts(turbo: false))
}

/// The standard screen's video memory holds the picture with room to spare.
@Test func videoMemoryHoldsTheStandardPicture() {
    for turbo in [false, true] {
        let facts = CubeBoard.facts(turbo: turbo)
        let bytes = CubeBoard.pictureBytes(rowPixels: facts.standardRowPixels, width: 1120, height: 832)
        #expect(bytes <= facts.videoMemoryBytes)
        #expect(bytes == (turbo ? 1120 * 832 / 4 : (831 * 1152 + 1120) / 4))
    }
    // A width that is not a multiple of four ends inside a byte, which counts whole.
    #expect(CubeBoard.pictureBytes(rowPixels: 8, width: 5, height: 2) == 4)
    #expect(CubeBoard.pictureBytes(rowPixels: 8, width: 5, height: 0) == 0)
}

@Test func twoBitsAPixelMostSignificantFirstAndZeroIsWhite() {
    // Two rows eight pixels apart, six shown: levels 0 1 2 3 0 1 | 3 3 2 2 1 1.
    let video: [UInt8] = [0b00_01_10_11, 0b00_01_11_11, 0b11_11_10_10, 0b01_01_00_00]
    let shades: [UInt8] = [255, 170, 85, 0]
    let expected = [0, 1, 2, 3, 0, 1, 3, 3, 2, 2, 1, 1].flatMap { level -> [UInt8] in
        [shades[level], shades[level], shades[level], 255]
    }
    #expect(CubeBoard.rgba(video: video, rowPixels: 8, width: 6, height: 2) == expected)
    // Bytes behind the picture are not read; an empty picture is empty.
    #expect(CubeBoard.rgba(video: video + [0xFF], rowPixels: 8, width: 6, height: 2) == expected)
    #expect(CubeBoard.rgba(video: [], rowPixels: 8, width: 6, height: 0).isEmpty)
}

@Test func everyByteValueConvertsAsFourPixels() {
    let video = (0..<256).map { UInt8($0) }
    let picture = CubeBoard.rgba(video: video, rowPixels: 1024, width: 1024, height: 1)
    for byte in 0..<256 {
        for pixel in 0..<4 {
            let level = UInt8(byte) >> UInt8(6 - pixel * 2) & 3
            let at = (byte * 4 + pixel) * 4
            #expect(picture[at] == 255 - level * 85 && picture[at + 1] == picture[at] && picture[at + 2] == picture[at])
            #expect(picture[at + 3] == 255)
        }
    }
}
