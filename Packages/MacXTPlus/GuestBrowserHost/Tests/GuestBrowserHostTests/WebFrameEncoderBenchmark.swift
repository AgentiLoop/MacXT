import Foundation
import Testing
@testable import GuestBrowserHost

/// Milliseconds per full-screen conversion at each depth. Runs only with WEB_BENCHMARK=1.
@Test(.enabled(if: ProcessInfo.processInfo.environment["WEB_BENCHMARK"] == "1"))
func webConversionBenchmark() {
    let (width, height) = (1120, 832)
    var state: UInt64 = 5
    let rgba: [UInt8] = (0..<width * height * 4).map { _ in
        state = state &* 6364136223846793005 &+ 1
        return UInt8(truncatingIfNeeded: state >> 40)
    }
    for depth in [WebFrameEncoder.Depth.gray, .color256, .color, .thousands, .trueColor] {
        let encoder = WebFrameEncoder(width: width, height: height, depth: depth)
        var checksum = 0
        let start = Date()
        for top in 0..<50 { checksum &+= rgba.withUnsafeBufferPointer { encoder.converted($0, top: top) }.count }
        print("WebFrameEncoder \(depth): \(String(format: "%.2f", Date().timeIntervalSince(start) * 1000 / 50)) ms/frame (\(checksum))")
    }
}
