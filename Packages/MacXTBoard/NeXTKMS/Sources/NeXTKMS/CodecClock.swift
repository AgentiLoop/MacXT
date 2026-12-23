// The converter for sound in: the monitor's codec, which turns the microphone's sound into bytes for
// the sound in channel. It keeps the time only. CLEANROOM_SPEC.md, 3.7.

import EmulatorAudio

public protocol SoundInputDMA {
    /// Takes bytes into the sound in channel's buffers and answers how many there was room for.
    mutating func soundIn(_ bytes: [UInt8], ram: inout [UInt8], interrupts: inout UInt32) -> Int
}

struct CodecClock {
    /// The channel moves a quad longword at a time.
    static let block = 16
    /// How long that many samples last, in 1/`parts` of a microsecond.
    private static let parts = 1_000_000
    private static let blockTime = Int(Double(block) * 1e6 / Codec.rate * Double(parts))

    private(set) var isRunning = false
    /// Microseconds until the next block is full.
    private(set) var wait = 0
    private var carry = 0

    mutating func start() {
        guard !isRunning else { return }
        (isRunning, carry) = (true, 0)
        fill()
    }

    mutating func stop() { isRunning = false }
    mutating func pass(_ microseconds: Int) { if isRunning { wait -= microseconds } }
    mutating func fill() { (wait, carry) = (Self.blockTime + carry).quotientAndRemainder(dividingBy: Self.parts) }
}
