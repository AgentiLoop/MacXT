import Testing
@testable import NeXTKMS

/// The sound box does not clamp what the filter gives it: at full scale, switching as harshly as
/// samples can, it must neither wrap round nor stray from the recurrence of CLEANROOM_SPEC.md, 3.6.
@Test func theFilterNeverLeavesTheRangeOfASample() {
    let p = 2.0 * 44100 * 50e-6, z = 2.0 * 44100 * 15e-6
    let a = (1 + z) / (1 + p), b = (1 - z) / (1 + p), c = (p - 1) / (1 + p)
    var box = SoundBox()
    box.setPins(0x08)
    var random: UInt32 = 5, x = [0.0, 0.0], y = [0.0, 0.0]
    for block in 0..<200 {
        var samples = (0..<512).map { index -> Int16 in
            random = random &* 1664525 &+ 1013904223
            // Long runs at either end, then noise between the two.
            let high = block % 2 == 0 ? (index / 64 + index % 2) % 2 == 0 : random >> 31 == 0
            return high ? .max : .min
        }
        let input = samples
        box.shape(&samples)
        for index in input.indices {
            let channel = index % 2, now = Double(input[index])
            y[channel] = a * now + b * x[channel] + c * y[channel]
            x[channel] = now
            #expect(abs(Double(samples[index]) - y[channel]) <= 0.5 + 1e-6)
        }
    }
}

/// At full volume with nothing switched in the samples are not touched; the most negative one,
/// which has no positive twin, survives every step.
@Test func plainSoundPassesThroughUntouched() {
    var box = SoundBox()
    let input: [Int16] = [.min, .max, -1, 1, 0, -32767]
    var samples = input
    box.shape(&samples)
    #expect(samples == input)
    box.attenuate(0xC0 | 5) // 10 dB
    box.shape(&samples)
    #expect(samples == [-10362, 10362, 0, 0, 0, -10362])
}

@Test func theConverterLaysOutItsFrames() {
    let bytes: [UInt8] = [0x12, 0x34, 0x80, 0x00, 0xFF, 0xFE, 0x7F, 0xFF, 0x55]
    var converter = Converter()
    for (repetition, expected) in [(Repetition.once, [0x1234, -32768, -2, 32767]),
                                   (.twice, [0x1234, -32768, 0x1234, -32768, -2, 32767, -2, 32767]),
                                   (.onceThenSilence, [0x1234, -32768, 0, 0, -2, 32767, 0, 0])] as [(Repetition, [Int16])] {
        converter.start(repetition)
        #expect(converter.samples(of: bytes) == expected)
    }
}

/// No drift: what whole microseconds leave over is carried from buffer to buffer.
@Test func theConverterKeepsTimeOverManyBuffers() {
    var converter = Converter(), total = 0
    converter.start(.once)
    for _ in 0..<44100 {
        converter.playFor(frames: 1)
        total += converter.wait
    }
    #expect(total == 1_000_000)
}

@Test func thePollListTakesTheUpperSevenNibbles() {
    let kernels = PollList(0x01FF_FFF1), nobody = PollList(0xFFFF_FFF1)
    #expect(kernels.asks(0) && kernels.asks(1) && !kernels.asks(2))
    #expect(!nobody.asks(0) && !nobody.asks(1))
    #expect(PollList.cleared.asks(0) && !PollList.cleared.asks(1))
}

/// Of the 256 command bytes only those a guest sends are taken; the rest are refused by name.
@Test func onlyKnownCommandsAreTaken() {
    let taken = (0...255).filter { (try? MonitorCommand(UInt8($0), data: 0)) != nil }
    #expect(taken == [0x00, 0x03, 0x07, 0x0B, 0x0F, 0x13, 0x17, 0x1B, 0x1F, 0x23, 0x27, 0x2B, 0x2F, 0x33, 0x37, 0x3B, 0x3F, 0xC2, 0xC4, 0xC5, 0xC6, 0xC7])
}
