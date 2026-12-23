// `--sound-output`: what a windowless guest plays, as a WAV file.

import EmulatorAudio
import Foundation

final class SoundRecording {
    let buffer = SoundBuffer()
    private let file: URL
    private var samples: [Int16] = []

    /// Writes an empty sound at once, so that a path that cannot be used is known before the run.
    init(file: URL) throws {
        self.file = file
        try Self.wav([]).write(to: file)
    }

    var seconds: Double { Double(samples.count / 2) / Double(SoundBuffer.rate) }

    /// To be called more than once in a second of guest time: the buffer holds no more.
    func drain() { samples += buffer.take(frames: SoundBuffer.rate) }

    func save() throws {
        drain()
        try Self.wav(samples).write(to: file)
    }

    /// Two 16-bit channels at 44.1 kHz.
    static func wav(_ samples: [Int16]) -> Data {
        let bytes = samples.count * 2, rate = SoundBuffer.rate
        var data = Data()
        func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        data += Data("RIFF".utf8); put(UInt32(36 + bytes)); data += Data("WAVEfmt ".utf8)
        put(UInt32(16)); put(UInt16(1)); put(UInt16(2)); put(UInt32(rate)); put(UInt32(rate * 4)); put(UInt16(4)); put(UInt16(16))
        data += Data("data".utf8); put(UInt32(bytes))
        samples.map(\.littleEndian).withUnsafeBytes { data.append(contentsOf: $0) }
        return data
    }
}
