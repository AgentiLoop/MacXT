import Foundation
import Testing
import GuestBrowserHost

// Straightforward per-pixel versions of the encoder's conversions, kept as the oracle the
// optimized encoder must match byte for byte.
private enum Reference {
    static let bayer: [[Int]] = [[0, 8, 2, 10], [12, 4, 14, 6], [3, 11, 1, 9], [15, 7, 13, 5]]
    static func quantize(_ value: Int, _ top: Int, _ t: Int) -> Int { min(top, (value * top + 16 * t + 8) / 255) }

    static func converted(_ rgba: [UInt8], _ e: WebFrameEncoder, top: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: e.rowBytes * e.height)
        for y in 0..<e.height {
            for x in 0..<e.width {
                let p = (y * e.width + x) * 4, line = y * e.rowBytes
                let (r, g, b) = (Int(rgba[p]), Int(rgba[p + 1]), Int(rgba[p + 2]))
                let t = bayer[(y + top) & 3][x & 3]
                switch e.depth {
                case .trueColor: out.replaceSubrange(line + x * 4..<line + x * 4 + 4, with: [rgba[p], rgba[p + 1], rgba[p + 2], 0xFF])
                case .gray: out[line + x / 4] |= UInt8(quantize((77 * r + 151 * g + 28 * b) >> 8, 3, t) << (6 - 2 * (x & 3)))
                case .color256: out[line + x] = UInt8(quantize(r, 7, t) << 5 | quantize(g, 7, t) << 2 | quantize(b, 3, t))
                case .thousands:
                    let pixel = quantize(r, 31, t) << 11 | quantize(g, 63, t) << 5 | quantize(b, 31, t)
                    out[line + 2 * x] = UInt8(pixel >> 8)
                    out[line + 2 * x + 1] = UInt8(pixel & 0xFF)
                case .color:
                    out[line + 2 * x] = UInt8(quantize(r, 15, t) << 4 | quantize(g, 15, t))
                    out[line + 2 * x + 1] = UInt8(quantize(b, 15, t) << 4 | 0xF)
                }
            }
        }
        return out
    }

    static func sharpened(_ rgba: [UInt8], width: Int, height: Int, smoothing: Int) -> [UInt8] {
        let pull = 100 - smoothing
        var out = rgba
        for y in 0..<height {
            for x in 0..<width {
                for channel in 0..<3 {
                    var low = 255, high = 0
                    for ny in max(0, y - 1)...min(height - 1, y + 1) {
                        for nx in max(0, x - 1)...min(width - 1, x + 1) {
                            let v = Int(rgba[(ny * width + nx) * 4 + channel])
                            (low, high) = (min(low, v), max(high, v))
                        }
                    }
                    let at = (y * width + x) * 4 + channel, value = Int(rgba[at])
                    let target = value - low < high - value ? low : high
                    out[at] = UInt8(value + (target - value) * pull / 100)
                }
            }
        }
        return out
    }

    static func runLength(_ data: ArraySlice<UInt8>, unit: Int) -> [UInt8] {
        let units = data.count / unit, base = data.startIndex
        func at(_ i: Int) -> ArraySlice<UInt8> { data[base + i * unit..<base + (i + 1) * unit] }
        func equal(_ i: Int, _ j: Int) -> Bool { at(i).elementsEqual(at(j)) }
        func repeatsThrice(from i: Int) -> Bool { i + 2 < units && equal(i, i + 1) && equal(i, i + 2) }
        var out: [UInt8] = [], i = 0
        while i < units {
            var run = 1
            while i + run < units, run < 129, equal(i, i + run) { run += 1 }
            if run >= 2 { out.append(UInt8(run + 126)); out += at(i); i += run; continue }
            var literal = 1
            while i + literal < units, literal < 128, !repeatsThrice(from: i + literal) { literal += 1 }
            out.append(UInt8(literal - 1))
            out += data[base + i * unit..<base + (i + literal) * unit]
            i += literal
        }
        return out
    }
}

/// A page-like picture: flat areas, gradients, text-like speckle, from a seed.
private func page(width: Int, height: Int, seed: UInt64) -> [UInt8] {
    var state = seed
    func next() -> UInt8 { state = state &* 6364136223846793005 &+ 1442695040888963407; return UInt8(truncatingIfNeeded: state >> 33) }
    var out = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
        for x in 0..<width {
            let p = (y * width + x) * 4
            switch (x / 37 + y / 23) % 4 {
            case 0: (out[p], out[p + 1], out[p + 2]) = (255, 255, 255)
            case 1: (out[p], out[p + 1], out[p + 2]) = (UInt8(x & 255), UInt8(y & 255), UInt8((x + y) & 255))
            case 2: (out[p], out[p + 1], out[p + 2]) = (next(), next(), next())
            default: let v: UInt8 = next() & 1 == 0 ? 0 : 200; (out[p], out[p + 1], out[p + 2]) = (v, v, v)
            }
            out[p + 3] = next()
        }
    }
    return out
}

private let depths: [WebFrameEncoder.Depth] = [.gray, .color256, .color, .thousands, .trueColor]

@Test func webConversionsMatchThePerPixelReference() {
    for (width, height) in [(1, 1), (3, 2), (5, 7), (61, 9), (130, 33)] {
        let rgba = page(width: width, height: height, seed: UInt64(width * 1000 + height))
        for depth in depths {
            let encoder = WebFrameEncoder(width: width, height: height, depth: depth)
            for top in [0, 1, 2, 3, 17] {
                #expect(rgba.withUnsafeBufferPointer { encoder.converted($0, top: top) } == Reference.converted(rgba, encoder, top: top))
            }
        }
        for smoothing in [0, 1, 40, 50, 99, 100] {
            #expect(WebFrameEncoder.sharpened(rgba, width: width, height: height, smoothing: smoothing)
                    == Reference.sharpened(rgba, width: width, height: height, smoothing: smoothing))
        }
    }
}

@Test func webSharpeningMatchesAtRowBoundaries() {
    var state: UInt64 = 71
    for width in [0, 1, 2, 3, 7, 32, 65] {
        for height in [0, 1, 2, 3, 4, 5, 8, 17] {
            let rgba: [UInt8] = (0..<(width * height * 4 + 7)).map { _ in
                state = state &* 6364136223846793005 &+ 1
                return UInt8(truncatingIfNeeded: state >> 32)
            }
            for smoothing in [0, 1, 40, 50, 99, 100] {
                let expected = Reference.sharpened(rgba, width: width, height: height, smoothing: smoothing)
                var actual = WebFrameEncoder.sharpened(rgba, width: width, height: height, smoothing: smoothing)
                #expect(actual == expected)
                actual[0] = rgba[0] ^ 255
                #expect(actual[0] != rgba[0])
            }
        }
    }
    let tie: [UInt8] = [0, 0, 0, 17, 100, 100, 100, 29, 200, 200, 200, 43]
    #expect(WebFrameEncoder.sharpened(tie, width: 3, height: 1, smoothing: 0)
            == [0, 0, 0, 17, 200, 200, 200, 29, 200, 200, 200, 43])
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SHARPEN_BENCHMARK"] == "1"))
func webSharpeningBenchmark() {
    for (width, height) in [(1120, 832), (1920, 1080)] {
        let frames = (0..<4).map { page(width: width, height: height, seed: UInt64($0)) }
        let expected = frames.map { WebFrameEncoder.sharpened($0, width: width, height: height, smoothing: 40) }
        let checksum = expected.reduce(UInt64(0)) { total, frame in
            frame.reduce(total) { ($0 &* 31) &+ UInt64($1) }
        }
        #expect(checksum == (width == 1120 ? 15389010899795760164 : 8663531160614944970))
        var samples: [Double] = []
        for _ in 0..<7 {
            let start = ProcessInfo.processInfo.systemUptime
            let actual = frames.map { WebFrameEncoder.sharpened($0, width: width, height: height, smoothing: 40) }
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            #expect(actual == expected)
        }
        print("SHARPEN \(width)x\(height) samples_ms \(samples) median_ms \(samples.sorted()[3]) checksum \(checksum)")
    }
}

@Test func webRunLengthMatchesTheReference() {
    var state: UInt64 = 9
    for length in [0, 1, 2, 3, 7, 64, 255, 256, 257, 1000, 4099] {
        for alphabet in [1, 2, 3, 16, 256] {
            let data: [UInt8] = (0..<length).map { i in
                state = state &* 6364136223846793005 &+ 1
                // Runs of a value, broken now and then.
                return (state >> 40) % 5 == 0 ? UInt8(truncatingIfNeeded: (state >> 20) % UInt64(alphabet)) : UInt8(i / 37 % alphabet)
            }
            for unit in [1, 2, 4, 8] {
                for start in [0, 1] where start <= data.count {
                    let slice = data[start...]
                    #expect(WebFrameEncoder.runLength(slice, unit: unit) == Reference.runLength(slice, unit: unit))
                }
            }
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_WEB_BENCHMARK"] == "1"))
func webEncoderBenchmark() {
    let (width, height) = (1120, 832)
    let frames = (0..<4).map { page(width: width, height: height, seed: UInt64($0)) }
    var report: [String] = []
    var checksum = 0
    for depth in depths {
        let encoder = WebFrameEncoder(width: width, height: height, depth: depth)
        let start = ProcessInfo.processInfo.systemUptime
        for frame in frames { checksum &+= frame.withUnsafeBufferPointer { encoder.converted($0, top: 1) }.reduce(0) { $0 &+ Int($1) } }
        report.append(String(format: "convert %d %.6f", depth.rawValue, ProcessInfo.processInfo.systemUptime - start))
    }
    var start = ProcessInfo.processInfo.systemUptime
    for frame in frames { checksum &+= Int(WebFrameEncoder.sharpened(frame, width: width, height: height, smoothing: 40)[4321]) }
    report.append(String(format: "sharpen %.6f", ProcessInfo.processInfo.systemUptime - start))
    start = ProcessInfo.processInfo.systemUptime
    for frame in frames { for unit in [1, 2, 4] { checksum &+= WebFrameEncoder.runLength(frame[...], unit: unit).count } }
    report.append(String(format: "runlength %.6f", ProcessInfo.processInfo.systemUptime - start))
    start = ProcessInfo.processInfo.systemUptime
    var encoder = WebFrameEncoder(width: width, height: height, depth: .color256)
    for frame in frames + frames { checksum &+= encoder.update(to: frame.withUnsafeBufferPointer { encoder.converted($0) }).count }
    report.append(String(format: "update %.6f", ProcessInfo.processInfo.systemUptime - start))
    print("WEB BENCH " + report.joined(separator: ", ") + " checksum \(checksum)")
}
