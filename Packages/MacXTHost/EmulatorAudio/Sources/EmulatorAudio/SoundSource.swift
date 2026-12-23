// What the guest records: 8-bit mu-law at the rate of the monitor's codec, and where it can come
// from. From CLEANROOM_SPEC.md, Part 6.
// Manual: ITU-T G.711 (mu-law); the rate is SND_RATE_CODEC of NeXT's sound/soundstruct.h.
import AVFoundation
import os

/// Sound for the guest to record. Asked by the emulation thread, which must never wait.
public protocol SoundSource: AnyObject, Sendable {
    /// The guest begins and stops recording. Each may come again without the other between.
    func begin()
    func end()
    /// The next `count` bytes; silence where there are none.
    func take(_ count: Int) -> [UInt8]
}

public enum Codec {
    /// Samples a second.
    public static let rate = 8012.8210513
    public static let silence: UInt8 = 0xFF

    /// Sign, three bits of exponent and four of mantissa, all inverted; the magnitude is 33 more than
    /// it was, in 14 bits (132, in the 16 of `sample`), so that the exponent is where its first 1 is.
    public static func encode(_ sample: Int16) -> UInt8 {
        let biased = min(Int(sample.magnitude), 32_635) + 132
        let exponent = Int.bitWidth - 1 - biased.leadingZeroBitCount - 7
        return ~(UInt8(sample < 0 ? 0x80 : 0) | UInt8(exponent << 4) | UInt8(biased >> (exponent + 3) & 15))
    }

    /// Turns sound of any kind into the codec's, a piece at a time without a seam between them.
    final class Encoder {
        private let converter: AVAudioConverter
        private let output: AVAudioFormat

        init?(from input: AVAudioFormat) {
            guard input.sampleRate > 0, input.channelCount > 0,
                  let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Codec.rate, channels: 1, interleaved: true),
                  let converter = AVAudioConverter(from: input, to: output) else { return nil }
            converter.sampleRateConverterQuality = AVAudioQuality.high.rawValue
            (self.converter, self.output) = (converter, output)
        }

        /// `last`: nothing follows, so what the converter still holds comes, too.
        func encode(_ sound: AVAudioPCMBuffer, last: Bool = false) -> [UInt8] {
            let room = AVAudioFrameCount(Double(sound.frameLength) * Codec.rate / sound.format.sampleRate) + 4096
            var bytes: [UInt8] = [], given = false, status = AVAudioConverterOutputStatus.haveData
            while status == .haveData, let piece = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: room) {
                status = converter.convert(to: piece, error: nil) { _, answer in
                    answer.pointee = !given ? .haveData : last ? .endOfStream : .noDataNow
                    defer { given = true }
                    return given ? nil : sound
                }
                guard piece.frameLength > 0, let samples = piece.int16ChannelData?[0] else { break }
                bytes += (0..<Int(piece.frameLength)).map { Codec.encode(samples[$0]) }
            }
            return bytes
        }
    }
}

/// A sound file played to the guest once, from the moment it first records.
public final class RecordedSound: SoundSource {
    private let bytes: [UInt8]
    private let taken = OSAllocatedUnfairLock(initialState: 0)

    public init(bytes: [UInt8]) { self.bytes = bytes }

    public convenience init(file url: URL) throws {
        let file = try AVAudioFile(forReading: url)
        guard let encoder = Codec.Encoder(from: file.processingFormat),
              let sound = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        if file.length > 0 { try file.read(into: sound) }
        self.init(bytes: encoder.encode(sound, last: true))
    }

    public func begin() {}
    public func end() {}

    public func take(_ count: Int) -> [UInt8] {
        let from = taken.withLock { taken in
            defer { taken = min(bytes.count, taken + count) }
            return taken
        }
        let piece = bytes[from..<min(bytes.count, from + count)]
        return piece + [UInt8](repeating: Codec.silence, count: count - piece.count)
    }
}
