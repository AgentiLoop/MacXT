// The keyboard, mouse and sound interface of a NeXT board: the registers at $0200E000 through
// which the board talks to the monitor's keyboard and mouse and to its sound box.
// No manual for it is held. Each rule is written from NeXT's own software and documents:
//   - NeXT's kernel (NeXTSTEP 3.3, /sdmach, which carries its symbols): mon_send, mon_csr_and,
//     mon_csr_or, mon_reset, km_send, km_reset, evinit, evintr, kmtrygetc, reconpoll, nmi,
//     process_kbd_event, process_mouse_event, AlphaLockFeedback, and the sound device's volume
//     and switch routines (snd_device_set_volume, snd_device_get_parms and those beside them);
//   - NeXT's sound driver (/usr/lib/kern_loader/Audio/audio_reloc): how sound out is started,
//     primed and stopped;
//   - the ROMs (Rev 2.5 v66, Rev 3.3 v74): the keyboard routines and the sound out test;
//   - NeXT's documentation on the NeXTSTEP 3.3 Developer disc: the keyboard's three special
//     key combinations, SNDSetVolume, SNDSetMute and SNDSetFilter;
//   - NetBSD's next68k keyboard driver (dev/nextkbd.c): the two flags of the status byte and
//     the bits of a key word.
// Which rule rests on which, and what was measured, is in this module's CLEANROOM_SPEC.md.

import EmulatorAudio
import Foundation

public protocol SoundOutputDMA {
    mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int>
    func soundBytes(in range: Range<Int>, ram: [UInt8]) -> [UInt8]
}

public extension SoundOutputDMA {
    func soundBytes(in range: Range<Int>, ram: [UInt8]) -> [UInt8] {
        Array(ram[range])
    }
}

public struct KMS {
    public enum Unsupported: Error, CustomStringConvertible {
        case command(UInt8, UInt32)
        case dataByte(UInt32)
        case keyboardInitiatedCPUReset
        public var description: String {
            switch self {
            case let .command(op, data): return String(format: "Unimplemented KMS command $%02X (data $%08X)", op, data)
            case let .dataByte(offset): return String(format: "Unimplemented byte write to the KMS data register (offset %d)", offset)
            case .keyboardInitiatedCPUReset: return "Unimplemented keyboard-initiated CPU reset"
            }
        }
    }

    // Bits of the board's interrupt status (NeXT's m68k/intr.h).
    public static let keyMouseIRQ: UInt32 = 0x0000_0008
    public static let overrunIRQ: UInt32 = 0x0000_0100
    public static let nmiIRQ: UInt32 = 0x8000_0000

    /// The twelve bytes a device address selects: the kernel's bus error handler takes
    /// $0200E000 to $0200E00B for the monitor's registers.
    public static func register(_ address: UInt32) -> UInt32? {
        let offset = address &- 0x0200_E000
        return offset < 12 ? offset : nil
    }

    /// What the monitor answers when the kernel asks for its revision (a turbo board's kernel
    /// does, and uses the newer volume command if the answer is not 0).
    public var revision: UInt8 = 0
    public private(set) var soundOutActive = false
    public var sink: SoundBuffer?
    /// Diagnostic word counts, retained across device resets; adapted from MacXT2.
    public private(set) var keyboardWordsReadByGuest = 0
    public private(set) var mouseWordsReadByGuest = 0

    /// Byte 0: the sound side.
    private enum Sound {
        static let outEnable: UInt8 = 0x80
        static let underrun: UInt8 = 0x20
        static let inEnable: UInt8 = 0x08
        static let overrun: UInt8 = 0x02
    }
    /// Byte 1: the keyboard and mouse side.
    private enum Input {
        static let interrupt: UInt8 = 0x80
        static let data: UInt8 = 0x40
        static let overrun: UInt8 = 0x20
        static let nmi: UInt8 = 0x10
    }
    /// Byte 2: the line to the monitor.
    private enum Line {
        static let enable: UInt8 = 0x02
        static let loopback: UInt8 = 0x01
    }
    /// A word of the data register at offset 8.
    private enum Word {
        /// Nothing answered. With bit 28 clear as well the ROM and the kernel take the word
        /// for a keyboard that was plugged in again and give it its address anew.
        static let noAnswer: UInt32 = 0x5000_0000
        /// A key word comes with this in its top byte, the keyboard's address 0 below it.
        static let keyboard: UInt32 = 0x1000_0000
        /// The mouse's address, 1.
        static let mouse: UInt32 = 0x0100_0000
        static let validKey: UInt32 = 0x0000_8000
        static let keyUp: UInt32 = 0x0000_0080
    }

    private var sound: UInt8 = 0
    private var input: UInt8 = 0
    private var line: UInt8 = 0
    private var command: UInt8 = 0
    private var received: UInt32 = 0
    /// The addresses the monitor asks for data, a nibble each ($F: none).
    private var pollList: UInt32 = 0

    // Sound out.
    private var doubled = false
    private var zeroFilled = false
    private var countdown = 0
    private var remainder = 0
    // The sound box: two switches and an attenuator for each channel.
    private var pins: UInt8 = 0
    private var shifter: UInt8 = 0
    private var clocked = 0
    private var muted = false
    private var lowPass = false
    private var gains = [1.0, 1.0]
    private var filterState = [0.0, 0.0]

    // NeXT Monitor ASIC 1162.00, sheet 11: fine steps of 2 dB, coarse steps
    // of 8 dB; coarse code 10 is infinite attenuation (raw counts 40...43).
    // Counts 44...63 are unspecified; extending silence to them is MacXT policy.
    private static let volumeGains: [Double] = [0] + (1...43).map { level in
        let count = 43 - level
        guard count < 40 else { return 0 }
        let decibels = -Double(8 * (count >> 2) + 2 * (count & 3))
        return pow(10, decibels / 20.0)
    }

    // F6 retains the assumed 50/15 µs curve. H(s) = r + (1-r)/(1+s*tau),
    // r = 15/50. A trapezoidal integrator needs one stored state per channel.
    private static let filterPole = 2.0 * 44100.0 * 50e-6
    private static let filterFeedthrough = 15.0 / 50.0

    public init() {}
    private var enabled: Bool { line & Line.enable != 0 }
    /// A word waits in the data register for the guest to read.
    public var recordPending: Bool { input & Input.data != 0 }
    public var soundOutQuietMicroseconds: Int { max(1, countdown) }

    /// The state after a reset of the machine. The sound box keeps its settings.
    public mutating func reset() {
        sound = 0
        input = 0
        line = 0
        command = 0
        received = 0
        pollList = 0
        soundOutActive = false
    }

    // MARK: Registers

    public mutating func readByte(at offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        let lane = offset & 15
        switch lane {
        case 0: return sound
        case 1: return input
        // Bits 6 to 4 are the line's clock and its two busy flags, which the software waits
        // out before a command: the line here is never busy.
        case 2: return line
        case 8...11:
            // Taking the word lets the next one come: NeXT's interrupt routine does nothing
            // else to acknowledge it.
            if recordPending {
                if received & 0x4F00_0000 == Word.mouse { mouseWordsReadByGuest &+= 1 }
                else if received & 0x5F00_8000 == Word.keyboard | Word.validKey { keyboardWordsReadByGuest &+= 1 }
            }
            input &= ~(Input.interrupt | Input.data)
            interrupts &= ~Self.keyMouseIRQ
            return UInt8(truncatingIfNeeded: received >> ((11 - lane) * 8))
        default: return 0
        }
    }

    public mutating func writeByte(_ value: UInt8, at offset: UInt32, interrupts: inout UInt32) throws {
        let lane = offset & 15
        switch lane {
        case 0:
            // The two enables are kept; a 1 clears underrun or overrun.
            sound = (sound & ~(Sound.outEnable | Sound.inEnable)) | (value & (Sound.outEnable | Sound.inEnable))
            sound &= ~(value & (Sound.underrun | Sound.overrun))
            if sound & (Sound.underrun | Sound.overrun) == 0 { interrupts &= ~Self.overrunIRQ }
        case 1:
            // A 1 clears overrun or the NMI.
            input &= ~(value & (Input.overrun | Input.nmi))
            if input & Input.nmi == 0 { interrupts &= ~Self.nmiIRQ }
        case 2: line = value & (Line.enable | Line.loopback)
        case 3: command = value
        case 4...7: throw Unsupported.dataByte(lane - 4)
        default: break
        }
    }

    /// A long written to the data register at offset 4 goes to the monitor with the command
    /// byte written before it.
    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws {
        guard enabled else { return }
        let top = UInt8(value >> 24)
        switch command {
        case 0x00:
            break
        case 0xC6:
            // The list of addresses to ask. With the line looped back the word comes in at
            // the receiver instead, as if a device had sent it: the kernel resets the machine
            // by sending itself the keyboard's reset keys.
            if line & Line.loopback != 0 { try receive(value, interrupts: &interrupts) } else { pollList = value }
        case 0xC5:
            // A word for one device: the address for a new keyboard ($EF), the keyboard's two
            // lights ($00, the lights in the next byte), or the question for the monitor's
            // revision ($F0), answered in bits 23 to 16. The software waits for a word after
            // each; one that brings nothing back is answered with "nothing answered".
            switch top {
            case 0xEF where value == 0xEF00_0000, 0x00: try receive(Word.noAnswer, interrupts: &interrupts)
            case 0xF0: try receive(UInt32(revision) << 16, interrupts: &interrupts)
            default: throw Unsupported.command(command, value)
            }
        case 0xC4: outputPins(top)
        case 0xC2: attenuate(top)
        case 0xC7:
            // One frame handed over directly: how the software primes a converter that
            // reports an underrun before its DMA channel has moved.
            if soundOutActive { play([top, UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]) }
        case let other where other & 0xC7 == 0x07:
            // Sound out: bit 3 on, bit 4 each frame twice (22.05 kHz), bit 5 a zero frame
            // for the second instead.
            if other & 0x08 != 0 {
                if !soundOutActive {
                    filterState = [0, 0]
                }
                soundOutActive = true
                doubled = other & 0x10 != 0
                zeroFilled = other & 0x20 != 0
                countdown = 1
                remainder = 0
            } else {
                soundOutActive = false
            }
        case let other where other & 0xC7 == 0x03:
            // Sound in: there is no microphone.
            if other & 0x08 != 0 { throw Unsupported.command(command, value) }
        default:
            throw Unsupported.command(command, value)
        }
    }

    // MARK: Keyboard and mouse

    private func polled(_ address: UInt32) -> Bool {
        stride(from: 28, through: 4, by: -4).contains { (pollList >> $0) & 15 == address }
    }

    /// A key goes down or up. `modifiers`: bit 0 Control, 1 and 2 the Shift keys, 3 and 4 the
    /// Command keys, 5 and 6 the Alternate keys (left first).
    public mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool, interrupts: inout UInt32) throws {
        // The Power key has a line of its own.
        guard keycode != 0x58, enabled, polled(0) else { return }
        let word = Word.keyboard | Word.validKey | UInt32(modifiers & 0x7F) << 8 | (down ? 0 : Word.keyUp) | UInt32(keycode & 0x7F)
        try receive(word, interrupts: &interrupts)
    }

    /// The mouse moved or a button changed. Each byte of the word has a button in bit 0, set
    /// while it is up, and above it seven bits of movement, which the kernel subtracts.
    public mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool, interrupts: inout UInt32) {
        guard enabled, polled(1) else { return }
        let x = UInt32((-max(-63, min(64, dx))) & 0x7F)
        let y = UInt32((-max(-63, min(64, dy))) & 0x7F)
        latch(Word.mouse | y << 9 | (right ? 0 : 0x100) | x << 1 | (left ? 0 : 1), interrupts: &interrupts)
    }

    /// A word arrives from the monitor. The interface itself acts on two key combinations
    /// of the keyboard (NeXT's documentation; the kernel's nmi and km_reset).
    private mutating func receive(_ word: UInt32, interrupts: inout UInt32) throws {
        if word & 0xF000_0000 == Word.keyboard, word & (Word.validKey | Word.keyUp) == Word.validKey {
            let key = word & 0x7F, held = (word >> 8) & 0x7F
            // Command-Alternate-*, the two keys at the lower left: the processor is reset.
            if key == 0x25 && held & 0x28 == 0x28 { throw Unsupported.keyboardInitiatedCPUReset }
            // The ~ key with the right Command key: the non-maskable interrupt. Its routine
            // reads the word to see whether the left one is held as well.
            if key == 0x26 && held & 0x10 != 0 {
                input |= Input.nmi
                interrupts |= Self.nmiIRQ
            }
        }
        latch(word, interrupts: &interrupts)
    }

    private mutating func latch(_ word: UInt32, interrupts: inout UInt32) {
        if input & Input.data != 0 { input |= Input.overrun }
        received = word
        input |= Input.interrupt | Input.data
        interrupts |= Self.keyMouseIRQ
    }

    // MARK: Sound out

    public mutating func passSoundOut(quietMicroseconds count: Int) {
        if soundOutActive { countdown -= count }
    }

    /// One microsecond of the converter: when the frames it has are played it takes the next
    /// buffer from the DMA channel, at 44100 frames a second, and reports an underrun if
    /// there is none.
    public mutating func soundOutMicrosecond<DMA: SoundOutputDMA>(dma: inout DMA, ram: [UInt8], interrupts: inout UInt32) {
        guard soundOutActive else { return }
        countdown -= 1
        guard countdown <= 0 else { return }
        // MacXT policy: one output-frame period, rounded up; not measured hardware timing.
        countdown = (1_000_000 + 44100 - 1) / 44100
        guard enabled else { return }
        let range = dma.soundOut(ram: ram, interrupts: &interrupts)
        guard !range.isEmpty else {
            sound |= Sound.underrun
            interrupts |= Self.overrunIRQ
            return
        }
        remainder += (range.count / 4) * (doubled ? 2 : 1) * 1_000_000
        countdown = remainder / 44100
        remainder %= 44100
        play(dma.soundBytes(in: range, ram: ram))
    }

    // MARK: The sound box

    /// The monitor's output pins (command $C4): pin 4 turns the speaker off, pin 3 switches
    /// the low-pass filter in; pins 2, 1 and 0 are the clock, data and load lines of the old
    /// monitor's attenuator. The kernel shifts eleven bits out, most significant first, each
    /// taken as the clock rises, and pulses load; the last eight are the attenuator's byte.
    private mutating func outputPins(_ now: UInt8) {
        let rising = now & ~pins
        pins = now
        muted = now & 0x10 != 0
        lowPass = now & 0x08 != 0
        if rising & 0x04 != 0 {
            shifter = shifter << 1 | (now >> 1 & 1)
            clocked += 1
        }
        if rising & 0x01 != 0 {
            if clocked >= 8 { attenuate(shifter) }
            clocked = 0
        }
    }

    /// One attenuator byte (what command $C2 gives a newer monitor directly): bit 7 selects
    /// the right channel, bit 6 the left, and the low six bits are 43 less the level, the
    /// levels being SNDSetVolume's 1 to 43 over NXSoundOut's range of 84 dB.
    private mutating func attenuate(_ byte: UInt8) {
        let level = max(0, 43 - Int(byte & 63))
        let gain = Self.volumeGains[level]
        if byte & 0x40 != 0 { gains[0] = gain }
        if byte & 0x80 != 0 { gains[1] = gain }
    }

    /// Frames of two 16-bit samples, left first, to the host.
    private mutating func play(_ bytes: [UInt8]) {
        guard let sink else { return }
        var samples: [Int16] = []
        let copies = doubled ? 2 : 1
        samples.reserveCapacity(bytes.count / 4 * copies * 2)
        for frame in 0..<(bytes.count / 4) {
            for copy in 0..<copies {
                for channel in 0..<2 {
                    let index = frame * 4 + channel * 2
                    let raw = Int16(bitPattern: UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]))
                    let input = copy == 1 && zeroFilled ? 0.0 : Double(raw)
                    var output = input
                    if lowPass {
                        let low = (input + filterState[channel]) / (1 + Self.filterPole)
                        filterState[channel] = input + (Self.filterPole - 1) * low
                        output = Self.filterFeedthrough * input + (1 - Self.filterFeedthrough) * low
                    }
                    samples.append(muted ? 0 : Int16(max(-32768, min(32767, (output * gains[channel]).rounded()))))
                }
            }
        }
        sink.append(samples)
    }
}
