import Foundation
import Testing
import EmulatorDisplay
@testable import MacXTCore

private func whiteReference(_ bytes: [UInt8], format: PictureFormat, width: Int, height: Int, rowBytes: Int) -> Bool {
    for y in 0..<height {
        for x in 0..<width {
            let row = y * rowBytes
            switch format {
            case .gray2:
                if (bytes[row + x / 4] >> (6 - 2 * (x % 4))) & 3 != 0 { return false }
            case .rgb444:
                let word = UInt16(bytes[row + x * 2]) << 8 | UInt16(bytes[row + x * 2 + 1])
                if word >> 4 != 0xFFF { return false }
            case .rgba, .rgbx:
                if Array(bytes[(row + x * 4)..<(row + x * 4 + 3)]) != [255, 255, 255] { return false }
            }
        }
    }
    return true
}

@Test func whiteFrameCheckIgnoresOnlyInvisibleBits() {
    for format in [PictureFormat.gray2, .rgb444, .rgba, .rgbx] {
        for width in [1, 2, 3, 4, 5, 7, 8, 31, 32, 33, 65] {
            let height = 3, visible = format.rowBytes(width: width)
            for padding in [0, 3, 17] {
                let pitch = visible + padding
                // Last row has no padding; trailing bits/alpha and other rows' padding vary.
                var white = [UInt8](repeating: 0xA5, count: (height - 1) * pitch + visible)
                for y in 0..<height {
                    for x in 0..<width {
                        let row = y * pitch
                        switch format {
                        case .gray2: white[row + x / 4] &= ~(3 << (6 - 2 * (x % 4)))
                        case .rgb444:
                            white[row + x * 2] = 255
                            white[row + x * 2 + 1] |= 0xF0
                        case .rgba, .rgbx:
                            for c in 0..<3 { white[row + x * 4 + c] = 255 }
                        }
                    }
                }
                #expect(MacXTCore.MetalDisplay.pictureIsWhite(white, format: format, width: width, height: height, rowBytes: pitch))
                // Flip every bit independently, including row padding and unused lanes.
                for index in white.indices {
                    for bit in 0..<8 {
                        var changed = white
                        changed[index] ^= 1 << bit
                        #expect(MacXTCore.MetalDisplay.pictureIsWhite(changed, format: format, width: width, height: height, rowBytes: pitch)
                                == whiteReference(changed, format: format, width: width, height: height, rowBytes: pitch))
                    }
                }
            }
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_WHITE_BENCHMARK"] == "1"))
func whiteFrameBenchmark() {
    for (width, height) in [(1120, 832), (1920, 1080)] {
        let pitch = width / 4 + 8
        for location in ["white", "late", "early"] {
            var frames = [[UInt8]]()
            for padding: UInt8 in [0xA5, 0x5A] {
                var bytes = [UInt8](repeating: padding, count: pitch * height)
                for y in 0..<height { bytes.replaceSubrange(y * pitch..<y * pitch + width / 4, with: repeatElement(UInt8(0), count: width / 4)) }
                if location == "late" { bytes[(height - 1) * pitch + width / 4 - 1] = 1 }
                if location == "early" { bytes[0] = 0x40 }
                frames.append(bytes)
            }
            for frame in frames {
                #expect(MacXTCore.MetalDisplay.pictureIsWhite(frame, format: .gray2, width: width, height: height, rowBytes: pitch) == (location == "white"))
            }
            var samples: [Double] = []
            for _ in 0..<7 {
                var checksum = 0
                let start = ProcessInfo.processInfo.systemUptime
                for n in 0..<100 {
                    if MacXTCore.MetalDisplay.pictureIsWhite(frames[n & 1], format: .gray2, width: width, height: height, rowBytes: pitch) { checksum += 1 }
                }
                samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                #expect(checksum == (location == "white" ? 100 : 0))
            }
            print("WHITE \(width)x\(height) \(location) samples_ms \(samples) median_ms \(samples.sorted()[3])")
        }
    }
}
