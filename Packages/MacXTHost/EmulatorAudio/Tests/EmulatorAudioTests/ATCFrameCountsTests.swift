import Testing
import EmulatorAudio
import Foundation

// Synthetic ATC streams; no guest sounds are needed.
private func sound(_ frames: [UInt8], format: UInt32 = 19, channels: UInt32 = 1, method: UInt32 = 2,
                   location: UInt32 = 28) -> [UInt8] {
    func long(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
    let header = long(0x2E73_6E64) + long(location) + long(UInt32(frames.count + 20)) + long(format) + long(22050) + long(channels)
    return header + [UInt8](repeating: 0, count: Int(location) - 24) + long(512) + long(method) + long(0) + long(1024) + long(0) + frames
}

/// A frame with `bits` presence bits and a count byte of `count`.
private func frame(bits: Int, exponent: UInt8 = 7, count: UInt8 = 0) -> [UInt8] {
    var presence = [UInt8](repeating: 0, count: 32)
    for bit in 0..<bits { presence[31 - bit / 8] |= 1 << (bit % 8) }
    return [count, exponent] + [UInt8](repeating: 0x11, count: 20) + presence
        + [UInt8](repeating: 0x73, count: 2 * ((bits + 3) / 4))
}

private func filtered(_ bytes: [UInt8], sixteenBitWords: Bool = true, enabled: Bool = true) -> [UInt8] {
    var filter = ATCFrameCounts()
    filter.enabled = enabled
    return bytes.map { filter.pass($0, sixteenBitWords: sixteenBitWords) }
}

/// The offsets whose bytes the filter changed, with the new values.
private func changes(_ bytes: [UInt8], _ result: [UInt8]) -> [Int: UInt8] {
    Dictionary(uniqueKeysWithValues: zip(bytes, result).enumerated().filter { $0.element.0 != $0.element.1 }.map { ($0.offset, $0.element.1) })
}

@Test func atcZeroCountsReachTheDSPAsFF() {
    let frames = frame(bits: 5) + [0, 16] + frame(bits: 0) + frame(bits: 256, exponent: 3)
    let bytes = sound(frames)
    #expect(changes(bytes, filtered(bytes)) == [48: 0xFF, 48 + 58: 0xFF, 48 + 60: 0xFF, 48 + 60 + 54: 0xFF])
}

@Test func atcPresentCountsAndPaddingAreUntouched() {
    let frames = frame(bits: 9, count: 60) + [2, 16] + frame(bits: 1, count: 56)
    let bytes = sound(frames) + [UInt8](repeating: 0, count: 64) // the zeros that end the stream
    #expect(filtered(bytes) == bytes)
}

@Test func atcShortFinalFrameStillGetsItsCount() {
    let bytes = sound([0, 16] + frame(bits: 8).dropLast(2)) + [UInt8](repeating: 0, count: 8)
    #expect(changes(bytes, filtered(bytes)) == [48: 0xFF, 50: 0xFF])
}

@Test func atcOtherStreamsAreUntouched() {
    let frames = frame(bits: 5)
    for bytes in [sound(frames, format: 1), sound(frames, format: 20), sound(frames, channels: 2), sound(frames, method: 1),
                  [UInt8](repeating: 0, count: 200)] {
        #expect(filtered(bytes) == bytes)
    }
    let bytes = sound(frames)
    #expect(filtered(bytes, sixteenBitWords: false) == bytes)
    #expect(filtered(bytes, enabled: false) == bytes)
}

@Test func atcStopsAtTheFirstFrameThatDoesNotFit() {
    // An exponent above 16, then a count that disagrees with the frame's size.
    let bad = sound(frame(bits: 4, exponent: 17) + frame(bits: 4))
    #expect(changes(bad, filtered(bad)) == [48: 0xFF])
    let wrong = sound(frame(bits: 4, count: 99) + frame(bits: 4))
    #expect(filtered(wrong) == wrong)
}

@Test func atcLongerHeaderIsSkipped() {
    let bytes = sound(frame(bits: 2), location: 40)
    #expect(changes(bytes, filtered(bytes)) == [60: 0xFF])
}

@Test func atcRestartBeginsANewStream() {
    var filter = ATCFrameCounts()
    let bytes = sound(frame(bits: 3))
    _ = [UInt8](repeating: 1, count: 30).map { filter.pass($0, sixteenBitWords: true) } // not a sound: passive
    #expect(bytes.map { filter.pass($0, sixteenBitWords: true) } == bytes)
    filter.restart()
    #expect(changes(bytes, bytes.map { filter.pass($0, sixteenBitWords: true) }) == [48: 0xFF])
}

@Test func atcPassiveTransitionsRequireRestart() {
    let bytes = sound(frame(bits: 5) + [0, 16], location: 1024)
    for cut in [0, 23, 24, 1023, 1043, 1044, 1045, 1066, bytes.count] {
        for disable in [false, true] {
            var filter = ATCFrameCounts()
            for byte in bytes.prefix(cut) { _ = filter.pass(byte, sixteenBitWords: true) }
            filter.enabled = !disable
            #expect(filter.pass(0xA5, sixteenBitWords: disable) == 0xA5)
            filter.enabled = true
            #expect(bytes.map { filter.pass($0, sixteenBitWords: true) } == bytes)
            filter.restart()
            #expect(changes(bytes, bytes.map { filter.pass($0, sixteenBitWords: true) }) == [1044: 0xFF, 1102: 0xFF])
        }
    }
    var disabled = ATCFrameCounts(enabled: false)
    disabled.restart()
    #expect(!disabled.enabled)
    #expect(bytes.map { disabled.pass($0, sixteenBitWords: true) } == bytes)
}

@Test func atcAllPresenceCountsAndStreamEnd() {
    for bits in 0...256 {
        let length = 54 + 2 * ((bits + 3) / 4)
        let bytes = sound(frame(bits: bits) + frame(bits: bits, count: UInt8(length)) + [0, 16], location: 24)
        let padded = bytes + [UInt8](repeating: 0, count: 200)
        #expect(changes(padded, filtered(padded)) == [44: 0xFF, 44 + 2 * length: 0xFF])
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ATC_BENCHMARK"] == "1"))
func atcFilterBenchmark() {
    var frames: [UInt8] = []
    for n in 0..<20_000 { frames += frame(bits: n % 257, count: 0) }
    let stream = sound(frames)
    let plain = [UInt8](repeating: 0x5A, count: stream.count)
    for (name, bytes, expected) in [("atc", stream, 1_202_590_410), ("passive", plain, 1_067_653_800)] {
        var samples: [Double] = []
        for _ in 0..<7 {
            var checksum = 0
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<5 {
                var filter = ATCFrameCounts()
                for byte in bytes { checksum &+= Int(filter.pass(byte, sixteenBitWords: true)) }
            }
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            #expect(checksum == expected)
        }
        print("ATC \(name) samples_ms \(samples) median_ms \(samples.sorted()[3]) checksum \(expected)")
    }
}
