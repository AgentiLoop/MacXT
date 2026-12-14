import Foundation
import Testing
import NeXTdimension
@testable import MacXTCore

private func colorVideo(turbo: Bool) -> [UInt8] {
    let count = BusMemory.pictureBytes(color: true, turbo: turbo, screen: .standard)
    return (0..<count).map { byte in
        let word = (byte / 2) & 0xFFFF
        return UInt8(truncatingIfNeeded: byte & 1 == 0 ? word >> 8 : word)
    }
}

@Test func colorConversionMatchesEveryWord() {
    for turbo in [false, true] {
        let video = colorVideo(turbo: turbo)
        let preserved = video
        let pixels = BusMemory.rgba(video: video, color: true, turbo: turbo)
        let pitch = BusMemory.rowPixels(turbo: turbo, screen: .standard)
        var expected = [UInt8]()
        expected.reserveCapacity(pixels.count)
        var seen = Set<UInt16>()
        for y in 0..<ScreenSize.standard.height {
            for x in 0..<ScreenSize.standard.width {
                let at = (y * pitch + x) * 2
                let word = UInt16(video[at]) << 8 | UInt16(video[at + 1])
                seen.insert(word)
                expected.append(UInt8(word >> 12) * 17)
                expected.append(UInt8(word >> 8 & 15) * 17)
                expected.append(UInt8(word >> 4 & 15) * 17)
                expected.append(255)
            }
        }
        #expect(seen.count == 65_536)
        #expect(pixels == expected)
        #expect(video == preserved)
        var changed = pixels
        changed[0] ^= 255
        #expect(changed[0] != pixels[0])
        #expect(BusMemory.rgba(video: video + [0xFF, 0xFF], color: true, turbo: turbo) == pixels)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_COLOR_BENCHMARK"] == "1"))
func colorConversionBenchmark() {
    for turbo in [false, true] {
        let video = colorVideo(turbo: turbo)
        let reference = BusMemory.rgba(video: video, color: true, turbo: turbo)
        var samples: [Double] = []
        for _ in 0..<7 {
            var checksum = 0
            let start = ProcessInfo.processInfo.systemUptime
            for frame in 0..<100 {
                let pixels = BusMemory.rgba(video: video, color: true, turbo: turbo)
                checksum += Int(pixels[(frame * 7919) % pixels.count])
            }
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let expected = (0..<100).reduce(0) { $0 + Int(reference[($1 * 7919) % reference.count]) }
            #expect(checksum == expected)
            print("COLOR checksum \(checksum)")
        }
        print("COLOR turbo \(turbo) samples_ms \(samples) median_ms \(samples.sorted()[3])")
    }
}
