import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// Adapted from MacXT2's DisplayFrameTests for MacXT's RGBA frame API.
@Suite struct DisplayFrameTests {
    @Test(arguments: [false, true])
    func monochromePixelsRespectScanlineLayout(turbo: Bool) throws {
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 128 * 1024), machine: turbo ? .cubeTurbo : .cube)
        let base: UInt32 = turbo ? 0x0C00_0000 : 0x0B00_0000
        let stride = turbo ? 280 : 288
        let width = 1120, height = 832
        try bus.writeByte(0x1B, at: base)
        try bus.writeByte(0xE4, at: base + 279)
        for offset in 280..<stride { try bus.writeByte(0xFF, at: base + UInt32(offset)) }
        try bus.writeByte(0x55, at: base + UInt32(stride))
        try bus.writeByte(0xFF, at: base + UInt32((height - 1) * stride + 279))

        let frame = bus.rgbaFrame()
        var expected = [UInt8](repeating: 255, count: width * height * 4)
        for (start, shades): (Int, [UInt8]) in [
            (0, [255, 170, 85, 0]), (width - 4, [0, 85, 170, 255]),
            (width, [170, 170, 170, 170]), (width * height - 4, [0, 0, 0, 0])
        ] {
            for (index, shade) in shades.enumerated() {
                let offset = (start + index) * 4
                expected.replaceSubrange(offset..<(offset + 4), with: [shade, shade, shade, 255])
            }
        }
        #expect(frame.count == width * height * 4)
        #expect(frame == expected)

        try bus.writeByte(0xFF, at: base)
        #expect(frame == expected)
        expected.replaceSubrange(0..<16, with: [0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255, 0, 0, 0, 255])
        #expect(bus.rgbaFrame() == expected)
    }

    @Test(arguments: [false, true])
    func colorPixelsRespectScanlineLayout(turbo: Bool) throws {
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 128 * 1024), machine: turbo ? .colorStationTurbo : .colorStation)
        let base: UInt32 = turbo ? 0x0C00_0000 : 0x2C00_0000
        let stride = turbo ? 2240 : 2304
        let width = 1120, height = 832
        let words: [UInt16] = [0xF00F, 0x0F0A, 0x00F5, 0x1230, 0xFFFF, 0x000F]
        for (index, word) in words.enumerated() { try bus.writeWord(word, at: base + UInt32(index * 2)) }
        try bus.writeWord(0xFFF0, at: base + 2238)
        for offset in 2240..<stride { try bus.writeByte(0xFF, at: base + UInt32(offset)) }
        try bus.writeWord(0x123F, at: base + UInt32(stride))
        try bus.writeWord(0xFFF0, at: base + UInt32((height - 1) * stride + 2238))

        let frame = bus.rgbaFrame()
        var expected = [UInt8](repeating: 0, count: width * height * 4)
        for pixel in 0..<(width * height) { expected[pixel * 4 + 3] = 255 }
        expected.replaceSubrange(0..<24, with: [
            255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255,
            17, 34, 51, 255, 255, 255, 255, 255, 0, 0, 0, 255
        ])
        for pixel in [width - 1, width * height - 1] {
            expected.replaceSubrange((pixel * 4)..<(pixel * 4 + 4), with: [255, 255, 255, 255])
        }
        expected.replaceSubrange((width * 4)..<(width * 4 + 4), with: [17, 34, 51, 255])
        #expect(frame.count == width * height * 4)
        #expect(frame == expected)

        try bus.writeWord(0, at: base)
        #expect(frame == expected)
        expected.replaceSubrange(0..<4, with: [0, 0, 0, 255])
        #expect(bus.rgbaFrame() == expected)
    }
}
