import Foundation
import Testing
import GuestScreen
@testable import MacXTMachine

@Test func monochromeConversionMatchesEveryPackedByte() {
    for turbo in [false, true] {
        let screen = ScreenSize.standard
        let pitch = BusMemory.rowPixels(color: false, turbo: turbo, screen: screen)
        let video = (0..<BusMemory.pictureBytes(color: false, turbo: turbo, screen: screen)).map { UInt8(truncatingIfNeeded: $0) }
        let actual = BusMemory.rgba(video: video, turbo: turbo, screen: screen)
        var expected = [UInt8]()
        expected.reserveCapacity(screen.width * screen.height * 4)
        for y in 0..<screen.height {
            for x in 0..<screen.width {
                let pixel = y * pitch + x
                let level = video[pixel / 4] >> (6 - (pixel & 3) * 2) & 3
                let gray = 255 - level * 85
                expected.append(contentsOf: [gray, gray, gray, 255])
            }
        }
        #expect(actual == expected)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DISPLAY_BENCHMARK"] == "1"))
func monochromeConversionBenchmark() {
    let video = (0..<BusMemory.pictureBytes(color: false, turbo: false, screen: .standard)).map { UInt8(truncatingIfNeeded: $0) }
    for sample in 0..<5 {
        var checksum = 0
        let start = ProcessInfo.processInfo.systemUptime
        for i in 0..<100 {
            let pixels = BusMemory.rgba(video: video)
            checksum += Int(pixels[(i * 7919) % pixels.count])
        }
        print("GRAY BENCH \(sample): \(ProcessInfo.processInfo.systemUptime - start) s checksum \(checksum)")
        #expect(checksum > 0)
    }
}
