import Testing
import MetalKit
import EmulatorDisplay

@MainActor @Test func displayUploadRejectsUnrepresentableLayouts() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let renderer = try MetalDisplay(device: device, width: 1, height: 1)
    let pixel: [UInt8] = [10, 20, 30, 255]
    let expected: [UInt8] = [30, 20, 10, 255]
    renderer.upload(pixel, width: 1, height: 1)
    for format: PictureFormat in [.rgba, .rgbx, .rgb444, .gray2] {
        for (width, height, stride) in [
            (Int.max, 1, Int.max), (Int.min, 1, 4), (0, 1, 4),
            (1, Int.max, Int.max), (1, Int.min, 4), (1, 0, 4),
            (1, 3, Int.max), (1, 2, Int.max), (1, 1, Int.min), (1, 1, 0)
        ] {
            renderer.upload(pixel, format: format, width: width, height: height, rowBytes: stride)
            #expect(try renderer.renderOffscreen(width: 1, height: 1) == expected)
        }
    }
    for width in [Int.min, -1, 0, Int.max / 4 + 1, Int.max] {
        renderer.upload(pixel, width: width, height: 1)
        #expect(try renderer.renderOffscreen(width: 1, height: 1) == expected)
    }
    // A stride need not fit after the final row; even Int.max is valid for one row.
    renderer.upload([40, 50, 60, 255], format: .rgba, width: 1, height: 1, rowBytes: Int.max)
    #expect(try renderer.renderOffscreen(width: 1, height: 1) == [60, 50, 40, 255])
}

@MainActor @Test func displayUploadBudgetPreservesPackedRowsAndFinalGaps() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let renderer = try MetalDisplay(device: device, width: 1, height: 1)
    for format: PictureFormat in [.rgba, .rgbx, .rgb444, .gray2] {
        for width in [1, 3, 4, 5] {
            for height in [1, 3] {
                let row = format == .gray2 ? (width + 3) / 4 : width * (format == .rgb444 ? 2 : 4)
                var packed: [[UInt8]] = []
                var expected: [UInt8] = []
                for y in 0..<height {
                    var bytes = [UInt8](repeating: 0, count: row)
                    for x in 0..<width {
                        let level = (x + y) % 4
                        switch format {
                        case .gray2:
                            bytes[x / 4] |= UInt8(level << (6 - (x % 4) * 2))
                            let shade = UInt8(255 - level * 85)
                            expected += [shade, shade, shade, 255]
                        case .rgb444:
                            bytes[x * 2] = UInt8((level << 4) | (3 - level))
                            bytes[x * 2 + 1] = 0xAF
                            expected += [170, UInt8((3 - level) * 17), UInt8(level * 17), 255]
                        case .rgba, .rgbx:
                            bytes.replaceSubrange(x * 4..<x * 4 + 4, with: [UInt8(level), 70, 90, 123])
                            expected += [90, 70, UInt8(level), format == .rgba ? 123 : 255]
                        }
                    }
                    packed.append(bytes)
                }
                for gap in [0, 1, 7] {
                    for finalGap in [false, true] {
                        var input: [UInt8] = []
                        for y in 0..<height {
                            input += packed[y]
                            if y < height - 1 || finalGap { input += Array(repeating: 0xEE, count: gap) }
                        }
                        renderer.upload(input, format: format, width: width, height: height, rowBytes: row + gap)
                        #expect(try renderer.renderOffscreen(width: width, height: height) == expected)
                        let short = Array(input.prefix((height - 1) * (row + gap) + row - 1))
                        renderer.upload(short, format: format, width: width, height: height, rowBytes: row + gap)
                        #expect(try renderer.renderOffscreen(width: width, height: height) == expected)
                    }
                }
            }
        }
    }
}
