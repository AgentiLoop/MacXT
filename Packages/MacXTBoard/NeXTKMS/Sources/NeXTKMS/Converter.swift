// The converter for sound out: 44100 frames a second of two 16-bit samples, left first, from the
// DMA channel's buffers. It keeps the time and lays out the frames; SoundBox.swift is what they
// pass through on the way to the speaker. CLEANROOM_SPEC.md, 3.5.

public protocol SoundOutputDMA {
    /// The next bytes to play, whole frames of four and no more than `most`, by where they lie; none
    /// if the channel has none.
    mutating func soundOut(atMost most: Int, ram: [UInt8], interrupts: inout UInt32) -> Range<Int>
    func soundBytes(in range: Range<Int>, ram: [UInt8]) -> [UInt8]
}

public extension SoundOutputDMA {
    func soundBytes(in range: Range<Int>, ram: [UInt8]) -> [UInt8] {
        Array(ram[range])
    }
}

/// How often the converter plays each frame of a buffer: twice for sounds of 22.05 kHz.
enum Repetition {
    case once, twice, onceThenSilence

    var frames: Int { self == .once ? 1 : 2 }
}

struct Converter {
    /// Bytes fetched at a time: 64 frames, 1.5 ms of sound. NeXT's sound driver looks for the channel
    /// to have moved on soon after a start, and by less than its buffer (MacXT2).
    static let block = 256

    private static let rate = 44100
    private static let second = 1_000_000

    private(set) var isRunning = false
    private(set) var repetition = Repetition.once
    /// Microseconds until the frames it has are played.
    private(set) var wait = 0
    /// What whole microseconds left over of the buffers played, in 1/44100 of one.
    private var carry = 0

    mutating func start(_ repetition: Repetition) {
        isRunning = true
        self.repetition = repetition
        wait = 1
        carry = 0
    }

    mutating func stop() { isRunning = false }

    mutating func pass(_ microseconds: Int) {
        if isRunning { wait -= microseconds }
    }

    /// With nothing to play it looks again after the time of one frame, as in MacXT2, rounded up.
    mutating func retry() { wait = (Self.second + Self.rate - 1) / Self.rate }

    mutating func playFor(frames: Int) {
        let due = frames * repetition.frames * Self.second + carry
        (wait, carry) = due.quotientAndRemainder(dividingBy: Self.rate)
    }

    /// The samples of a buffer as they are played, repeated frames and all. A frame is moved as
    /// one long; bytes short of one are dropped.
    func samples(of bytes: [UInt8]) -> [Int16] {
        let frames = bytes.count / 4, count = frames * 2 * repetition.frames
        return [Int16](unsafeUninitializedCapacity: count) { samples, initialized in
            bytes.withUnsafeBytes { source in
                let target = UnsafeMutableRawBufferPointer(samples)
                switch repetition {
                case .once:
                    for frame in 0..<frames { target.storeBytes(of: Self.frame(source, frame), toByteOffset: frame * 4, as: UInt32.self) }
                case .twice:
                    for frame in 0..<frames {
                        let long = UInt64(Self.frame(source, frame))
                        target.storeBytes(of: long << 32 | long, toByteOffset: frame * 8, as: UInt64.self)
                    }
                case .onceThenSilence:
                    for frame in 0..<frames {
                        target.storeBytes(of: UInt64(Self.frame(source, frame)), toByteOffset: frame * 8, as: UInt64.self)
                    }
                }
            }
            initialized = count
        }
    }

    /// A frame with each sample's two bytes turned round for the host.
    @inline(__always) private static func frame(_ source: UnsafeRawBufferPointer, _ index: Int) -> UInt32 {
        let long = source.loadUnaligned(fromByteOffset: index * 4, as: UInt32.self)
        return (long & 0x00FF_00FF) << 8 | (long >> 8) & 0x00FF_00FF
    }
}
