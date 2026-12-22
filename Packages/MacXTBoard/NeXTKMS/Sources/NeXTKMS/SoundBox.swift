// The monitor's sound box: the speaker's switch, the low-pass filter and an attenuator for each
// channel. The kernel sets them through output pins, or an attenuator byte at a time on a newer
// monitor. CLEANROOM_SPEC.md, 3.6.

import Foundation

struct SoundBox {
    /// The output pins. The low three are the lines of an old monitor's serial attenuator.
    private struct Pins: OptionSet {
        let rawValue: UInt8
        static let speakerOff = Pins(rawValue: 0x10)
        static let lowPass = Pins(rawValue: 0x08)
        static let clock = Pins(rawValue: 0x04)
        static let data = Pins(rawValue: 0x02)
        static let load = Pins(rawValue: 0x01)
    }

    private var pins: Pins = []
    private var shifter: UInt8 = 0
    private var shifted = 0
    /// Left and right.
    private var gains = SIMD2<Double>(1, 1)
    private var filter = Deemphasis()

    // MARK: Settings

    /// Bits go in on the clock's rising edge, most significant first; the kernel sends eleven, of
    /// which the last eight are the attenuator's byte, taken as load rises.
    mutating func setPins(_ value: UInt8) {
        let now = Pins(rawValue: value), rising = now.subtracting(pins)
        pins = now
        if rising.contains(.clock) {
            shifter = shifter << 1 | (now.contains(.data) ? 1 : 0)
            shifted += 1
        }
        if rising.contains(.load) {
            if shifted >= 8 { attenuate(shifter) }
            shifted = 0
        }
    }

    /// An attenuator byte: bit 7 selects the right channel, bit 6 the left, and the low six bits
    /// count steps of 2 dB (NeXT Monitor ASIC 1162.00, sheet 11). From 40 on it is silence: up to
    /// 43 by that sheet, beyond it, where the sheet says nothing, by MacXT's choice.
    mutating func attenuate(_ byte: UInt8) {
        let steps = byte & 63
        let gain = steps < 40 ? pow(10, -Double(2 * steps) / 20) : 0
        if byte & 0x40 != 0 { gains[0] = gain }
        if byte & 0x80 != 0 { gains[1] = gain }
    }

    /// Sound out starts from rest.
    mutating func settle() { filter = Deemphasis() }

    // MARK: Sound

    /// Turns the converter's samples into what the speaker gets, in place. Whatever is switched
    /// out costs nothing: at full volume with the filter out the samples are left alone.
    mutating func shape(_ samples: inout [Int16]) {
        let silent = pins.contains(.speakerOff), gains = silent ? SIMD2(0, 0) : self.gains
        if pins.contains(.lowPass) {
            // The filter hears the sound with the speaker off, too.
            filter = samples.withUnsafeMutableBufferPointer { [filter] samples in
                var filter = filter // in registers for the length of the loop
                for left in stride(from: 0, to: samples.count, by: 2) {
                    let output = filter.pass(SIMD2(Double(samples[left]), Double(samples[left + 1]))) * gains
                    samples[left] = Self.sample(output[0])
                    samples[left + 1] = Self.sample(output[1])
                }
                return filter
            }
        } else if gains == SIMD2(0, 0) {
            samples = [Int16](repeating: 0, count: samples.count)
        } else if gains != SIMD2(1, 1) {
            let left = gains[0], right = gains[1]
            samples.withUnsafeMutableBufferPointer { samples in
                for frame in 0..<samples.count / 2 {
                    samples[frame * 2] = Self.sample(Double(samples[frame * 2]) * left)
                    samples[frame * 2 + 1] = Self.sample(Double(samples[frame * 2 + 1]) * right)
                }
            }
        }
    }

    /// The nearest whole number, halves away from zero, of a value that fits a sample. Added to
    /// 1.5 * 2^52 a whole number stands in the low bits of the sum: unlike Int16(_:) that needs no
    /// check for each sample, so the compiler can do several at once.
    @inline(__always) private static func sample(_ value: Double) -> Int16 {
        Int16(truncatingIfNeeded: (value.rounded(.toNearestOrAwayFromZero) + 6_755_399_441_055_744).bitPattern)
    }
}

/// Undoes the emphasis of sounds recorded with it, both channels at once: the 50 and 15
/// microsecond curve of digital audio (assumed), H(s) = r + (1 - r) / (1 + 50 us * s) with
/// r = 15/50. The low-pass part is a trapezoidal integrator, its input and output sums kept.
struct Deemphasis {
    private static let pole = 2.0 * 44100.0 * 50e-6
    private static let feedthrough = 15.0 / 50.0
    // Each frame waits for the one before it: what is carried from one to the next is kept to a
    // multiplication and an addition, with the divisions done once, here.
    private static let feedback = (pole - 1) / (pole + 1)
    private static let lowPass = (1 - feedthrough) / (pole + 1)

    private var last = SIMD2<Double>(0, 0)
    private var sum = SIMD2<Double>(0, 0)

    /// The output never leaves the range of the input: every term of the filter's response to an
    /// impulse is positive, and they add up to 1.
    @inline(__always) mutating func pass(_ input: SIMD2<Double>) -> SIMD2<Double> {
        sum = (input + last) + Self.feedback * sum
        last = input
        return Self.feedthrough * input + Self.lowPass * sum
    }
}
