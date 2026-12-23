import AVFoundation
import Foundation
import os
import Testing
@testable import EmulatorAudio

// No test here opens a microphone of the Mac's: what opens one is replaced.

private func decode(_ byte: UInt8) -> Int {
    let code = Int(~byte), size = ((code & 15) << 3 + 132) << (code >> 4 & 7) - 132
    return code & 0x80 == 0 ? size : -size
}

@Test func muLawIsThatOfG711() {
    // G.711's table 2a and 2b: the ends, zero from both sides, and where segments meet.
    for (sample, code): (Int16, UInt8) in [(0, 0xFF), (-1, 0x7F), (32767, 0x80), (-32768, 0x00), (32635, 0x80), (124, 0xEF), (-124, 0x6F), (1000, 0xCE)] {
        #expect(Codec.encode(sample) == code, "\(sample)")
    }
    var last = Int.min
    for sample in stride(from: Int16.min, through: Int16.max - 16, by: 16) {
        let value = decode(Codec.encode(sample))
        #expect(value >= last && abs(value - Int(sample)) <= max(8, abs(Int(sample)) / 30))
        last = value
    }
    #expect(decode(Codec.silence) == 0)
}

private func tone(_ seconds: Double, rate: Double = 48_000, channels: UInt32 = 2, hertz: Double = 1000) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!, frames = Int(seconds * rate)
    let sound = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
    sound.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<Int(channels) { for frame in 0..<frames { sound.floatChannelData![channel][frame] = Float(sin(2 * .pi * hertz * Double(frame) / rate) / 2) } }
    return sound
}

/// How loud a tone is in recorded bytes.
private func strength(_ bytes: ArraySlice<UInt8>, _ hertz: Double) -> Double {
    var sum = SIMD2<Double>(0, 0)
    for (index, byte) in bytes.enumerated() {
        let turn = 2 * .pi * hertz * Double(index) / Codec.rate
        sum += Double(decode(byte)) * SIMD2(cos(turn), sin(turn))
    }
    return 2 * (sum * sum).sum().squareRoot() / Double(bytes.count)
}

@Test func soundIsRecordedAtTheCodecsRate() throws {
    let whole = tone(1), encoder = try #require(Codec.Encoder(from: whole.format))
    let bytes = encoder.encode(whole, last: true)
    #expect(abs(bytes.count - 8013) <= 2)
    #expect(abs(strength(bytes[1000..<7000], 1000) - 16_384) < 200 && strength(bytes[1000..<7000], 1100) < 200)
    // Above half the rate nothing may come through as something else.
    let high = tone(1, hertz: 6000), other = try #require(Codec.Encoder(from: high.format)).encode(high, last: true)
    #expect(other[1000..<7000].allSatisfy { abs(decode($0)) < 200 })
    // In pieces, as the Mac gives it, there is no seam.
    let pieces = try #require(Codec.Encoder(from: whole.format))
    var joined: [UInt8] = []
    for start in stride(from: 0, to: 48_000, by: 4800) {
        let piece = AVAudioPCMBuffer(pcmFormat: whole.format, frameCapacity: 4800)!
        piece.frameLength = 4800
        for channel in 0..<2 { piece.floatChannelData![channel].update(from: whole.floatChannelData![channel] + start, count: 4800) }
        joined += pieces.encode(piece, last: start == 43_200)
    }
    #expect(joined == bytes)
}

@Test func aFileIsRecordedOnce() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
    defer { try? FileManager.default.removeItem(at: url) }
    let sound = tone(0.5, rate: 22_050, channels: 1)
    try AVAudioFile(forWriting: url, settings: sound.format.settings).write(from: sound)
    let source = try RecordedSound(file: url), first = source.take(3000)
    #expect(strength(first[500..<2500], 1000) > 15_000)
    let rest = source.take(3000)
    #expect(rest.count == 3000 && rest[1200...].allSatisfy { $0 == Codec.silence })
    #expect(source.take(16) == [UInt8](repeating: Codec.silence, count: 16))
    #expect(throws: (any Error).self) { try RecordedSound(file: URL(fileURLWithPath: "/etc/hosts")) }
}

/// Lumps of a tenth of a second that come late or early by up to 15 ms, and a Mac's clock that is
/// half a thousandth off: after ten minutes the guest has missed next to nothing, and is not behind.
@Test(arguments: [0.9995, 1.0005]) func lumpsBecomeAnEvenStream(clock: Double) {
    var sound = LumpySound(), random = 12_345, due = 0.0, next = 0, number = 0
    var silent = 0, jumps = 0, last: Int?, longest = 0
    for block in 0..<300_000 {
        let time = Double(block) * 16 / Codec.rate
        while due <= time {
            sound.append((0..<801).map { UInt8(truncatingIfNeeded: (number + $0) % 251) })
            number += 801
            next += 1
            random = (random &* 1_103_515_245 &+ 12_345) & 0x7FFF_FFFF
            due = Double(next) * 801 / Codec.rate * clock + Double(random % 30) / 1000 - 0.015
        }
        longest = max(longest, sound.count)
        for byte in sound.take(16) {
            guard byte != Codec.silence else { silent += 1; last = nil; continue }
            if let last, Int(byte) != (last + 1) % 251 { jumps += 1 }
            last = Int(byte)
        }
    }
    #expect(silent < 6000 && jumps <= 6)            // of 4.8 million
    #expect(longest <= 2 * (801 + LumpySound.lastMargin))
}

@Test func soundWaitsForTheSecondLumpToBeSafe() {
    var sound = LumpySound()
    #expect(sound.take(3) == [255, 255, 255])
    sound.append([UInt8](repeating: 1, count: 400))
    #expect(!sound.isFlowing && sound.take(2) == [255, 255] && sound.count == 400)
    sound.append([UInt8](repeating: 2, count: 400))
    #expect(sound.isFlowing && sound.take(401) == [UInt8](repeating: 1, count: 400) + [2])
    #expect(sound.take(400) == [UInt8](repeating: 2, count: 399) + [255] && !sound.isFlowing)
}

// MARK: The microphone

private final class Fake: OpenMicrophone, @unchecked Sendable {
    struct State {
        var log: [String] = []
        var sound: (@Sendable ([UInt8]) -> Void)?, changed: (@Sendable () -> Void)?
        var answers: [@Sendable (Bool) -> Void] = []
        var fails = false
    }
    typealias Notes = OSAllocatedUnfairLock<State>
    private let notes: Notes
    init(_ notes: Notes) { self.notes = notes; notes.withLock { $0.log.append("open") } }
    deinit { notes.withLock { $0.log.append("close") } }

    static func microphone(_ notes: Notes, isAllowed: Bool = true, waits: Bool = false) -> Microphone {
        Microphone(isAllowed: isAllowed, permission: { answer in
            notes.withLock { $0.log.append("ask") }
            if waits { notes.withLock { $0.answers.append(answer) } } else { answer(true) }
        }, opener: { sound, changed in
            guard !notes.withLock({ $0.fails }) else { throw Microphone.Failure("none") }
            notes.withLock { ($0.sound, $0.changed) = (sound, changed) }
            return Fake(notes)
        })
    }
}

/// Lets what the queue has put on itself be done, too.
private func settled(_ microphone: Microphone) -> Bool { _ = microphone.isOpen; return microphone.isOpen }

@Test func theMicrophoneIsOpenOnlyWhileTheGuestRecords() {
    let notes = Fake.Notes(initialState: .init()), microphone = Fake.microphone(notes)
    #expect(!settled(microphone) && notes.withLock { $0.log } == [])
    microphone.begin()
    microphone.begin()
    #expect(settled(microphone))
    notes.withLock { $0.sound }?([UInt8](repeating: 7, count: 100))
    notes.withLock { $0.sound }?([UInt8](repeating: 8, count: 200))
    #expect(microphone.take(101) == [UInt8](repeating: 255, count: 101))        // 360 have to wait
    notes.withLock { $0.sound }?([UInt8](repeating: 9, count: 100))
    #expect(microphone.take(101) == [UInt8](repeating: 7, count: 100) + [8])
    microphone.end()
    #expect(!settled(microphone) && notes.withLock { $0.log } == ["ask", "open", "close"])
    #expect(microphone.take(2) == [255, 255])
    // Switched off by the user, also in the middle.
    microphone.begin()
    #expect(settled(microphone))
    microphone.allow(false)
    #expect(!settled(microphone))
    microphone.allow(true)
    #expect(settled(microphone))
    // Another input: it is opened again.
    notes.withLock { $0.changed }?()
    #expect(settled(microphone) && notes.withLock { $0.log.filter { $0 == "open" }.count } == 4)
    microphone.end()
    let barred = Fake.microphone(notes, isAllowed: false)
    notes.withLock { $0.log = [] }
    barred.begin()
    #expect(!settled(barred) && barred.failure == nil && !notes.withLock { $0.log.contains("ask") })
}

@Test func anAnswerThatComesTooLateOpensNothing() {
    let notes = Fake.Notes(initialState: .init()), microphone = Fake.microphone(notes, waits: true)
    microphone.begin()
    #expect(!settled(microphone))
    microphone.end()
    _ = settled(microphone)
    notes.withLock { $0.answers.removeFirst() }(true)
    #expect(!settled(microphone) && notes.withLock { $0.log } == ["ask"])
    // Refused, it says so, until the recording is over.
    microphone.begin()
    _ = settled(microphone)
    notes.withLock { $0.answers.removeFirst() }(false)
    #expect(!settled(microphone) && microphone.failure?.contains("Privacy") == true)
    microphone.end()
    #expect(!settled(microphone) && microphone.failure == nil)
    let broken = Fake.microphone(notes)
    notes.withLock { $0.fails = true }
    broken.begin()
    #expect(!settled(broken) && broken.failure?.contains("none") == true)
}
