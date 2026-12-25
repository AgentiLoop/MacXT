// The keyboard, mouse and sound interface of a NeXT board: the registers at $0200E000 through
// which the board talks to the monitor's keyboard and mouse and to its sound box.
//
// This file is the interface as the guest sees it: twelve registers and three interrupts.
// MonitorCommand.swift is what goes down the line to the monitor, MonitorWord.swift what comes
// back up, Converter.swift the clock of sound out, SoundBox.swift the way to the speaker and
// CodecClock.swift the clock of sound in.
//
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

    /// Byte 0: the sound side. The enables are kept as written, the faults cleared by a 1.
    private struct SoundStatus: OptionSet {
        let rawValue: UInt8
        static let enables = SoundStatus(rawValue: 0x88)
        static let underrun = SoundStatus(rawValue: 0x20)
        static let overrun = SoundStatus(rawValue: 0x02)
        static let faults: SoundStatus = [.underrun, .overrun]
    }

    /// Byte 1: the keyboard and mouse side.
    private struct InputStatus: OptionSet {
        let rawValue: UInt8
        /// The interrupt bit and the one that says a word is there: they come and go together.
        static let arrived = InputStatus(rawValue: 0xC0)
        static let overrun = InputStatus(rawValue: 0x20)
        static let nmi = InputStatus(rawValue: 0x10)
    }

    /// Byte 2: the line to the monitor.
    private struct Line: OptionSet {
        let rawValue: UInt8
        static let on = Line(rawValue: 0x02)
        static let loopedBack = Line(rawValue: 0x01)
    }

    /// What the monitor answers when the kernel asks for its revision (a turbo board's kernel
    /// does, and uses the newer volume command if the answer is not 0).
    public var revision: UInt8 = 0
    public var sink: SoundBuffer?
    /// What the microphone hears; without one, silence.
    public var source: (any SoundSource)?
    /// Diagnostic word counts, retained across device resets; adapted from MacXT2.
    public private(set) var keyboardWordsReadByGuest = 0
    public private(set) var mouseWordsReadByGuest = 0

    private var sound: SoundStatus = []
    private var input: InputStatus = []
    private var line: Line = []
    private var command: UInt8 = 0
    private var received = MonitorWord()
    private var pollList = PollList.cleared
    private var converter = Converter()
    private var soundBox = SoundBox()
    private var codec = CodecClock()

    public init() {}

    /// A word waits in the data register for the guest to read.
    public var recordPending: Bool { !input.isDisjoint(with: .arrived) }
    public var soundOutActive: Bool { converter.isRunning }
    public var soundOutQuietMicroseconds: Int { max(1, converter.wait) }

    /// The state after a reset of the machine. The sound box keeps its settings.
    public mutating func reset() {
        sound = []
        input = []
        line = []
        command = 0
        received = MonitorWord()
        pollList = .cleared
        converter.stop()
        stopRecording()
    }

    // MARK: Registers

    public mutating func readByte(at offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        let lane = offset & 15
        switch lane {
        case 0: return sound.rawValue
        case 1: return input.rawValue
        // Bits 6 to 4 are the line's clock and its two busy flags, which the software waits
        // out before a command: the line here is never busy.
        case 2: return line.rawValue
        case 8...11:
            takeWord(&interrupts)
            return UInt8(truncatingIfNeeded: received.bits >> ((11 - lane) * 8))
        default: return 0
        }
    }

    /// Reading any byte of the word lets the next one come: NeXT's interrupt routine does
    /// nothing else to acknowledge it.
    private mutating func takeWord(_ interrupts: inout UInt32) {
        if recordPending {
            switch received.sender {
            case .keyboard: keyboardWordsReadByGuest &+= 1
            case .mouse: mouseWordsReadByGuest &+= 1
            case .other: break
            }
        }
        input.subtract(.arrived)
        interrupts &= ~Self.keyMouseIRQ
    }

    public mutating func writeByte(_ value: UInt8, at offset: UInt32, interrupts: inout UInt32) throws {
        let lane = offset & 15
        switch lane {
        case 0:
            let written = SoundStatus(rawValue: value)
            sound = sound.intersection(.faults).subtracting(written).union(written.intersection(.enables))
            if sound.isDisjoint(with: .faults) { interrupts &= ~Self.overrunIRQ }
        case 1:
            input.subtract(InputStatus(rawValue: value).intersection([.overrun, .nmi]))
            if !input.contains(.nmi) { interrupts &= ~Self.nmiIRQ }
        case 2: line = Line(rawValue: value).intersection([.on, .loopedBack])
        case 3: command = value
        case 4...7: throw Unsupported.dataByte(lane - 4)
        default: break
        }
    }

    /// A long written to the data register at offset 4 goes to the monitor with the command
    /// byte written before it.
    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws {
        guard line.contains(.on) else { return }
        switch try MonitorCommand(command, data: value) {
        case .nothing: break
        // Looped back, the word comes in at the receiver as if a device had sent it: the kernel
        // resets the machine by sending itself the keyboard's reset keys.
        case let .poll(word) where line.contains(.loopedBack): try receive(MonitorWord(bits: word), &interrupts)
        case let .poll(word): pollList = PollList(word)
        // The software waits for a word after each of these two.
        case .tellKeyboard: try receive(.nothingAnswered, &interrupts)
        case .askRevision: try receive(.revision(revision), &interrupts)
        case let .setPins(pins): soundBox.setPins(pins)
        case let .attenuate(byte): soundBox.attenuate(byte)
        case let .playFrame(frame):
            if soundOutActive { play(withUnsafeBytes(of: frame.bigEndian) { Array($0) }) }
        case let .startSound(repetition):
            if !soundOutActive { soundBox.settle() }
            converter.start(repetition)
        case .stopSound: converter.stop()
        case .startRecording:
            codec.start()
            source?.begin()
        case .stopRecording: stopRecording()
        }
    }

    // MARK: Keyboard and mouse

    /// Whether a device's words get through: the line is on and the monitor asks for them.
    private func hears(_ address: Int) -> Bool { line.contains(.on) && pollList.asks(address) }

    /// A key goes down or up. `modifiers`: bit 0 Control, 1 and 2 the Shift keys, 3 and 4 the
    /// Command keys, 5 and 6 the Alternate keys (left first).
    public mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool, interrupts: inout UInt32) throws {
        // The Power key has a line of its own.
        guard keycode != 0x58, hears(0) else { return }
        try receive(.key(keycode, held: modifiers, down: down), &interrupts)
    }

    /// The mouse moved or a button changed.
    public mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool, interrupts: inout UInt32) {
        guard hears(1) else { return }
        latch(.mouse(dx: dx, dy: dy, left: left, right: right), &interrupts)
    }

    /// A word arrives from the monitor.
    private mutating func receive(_ word: MonitorWord, _ interrupts: inout UInt32) throws {
        switch word.chord {
        case .reset: throw Unsupported.keyboardInitiatedCPUReset
        case .interrupt:
            input.insert(.nmi)
            interrupts |= Self.nmiIRQ
        case nil: break
        }
        latch(word, &interrupts)
    }

    private mutating func latch(_ word: MonitorWord, _ interrupts: inout UInt32) {
        if recordPending { input.insert(.overrun) }
        received = word
        input.formUnion(.arrived)
        interrupts |= Self.keyMouseIRQ
    }

    // MARK: Sound in

    public var soundInActive: Bool { codec.isRunning }
    public var soundInQuietMicroseconds: Int { max(1, codec.wait) }
    public mutating func passSoundIn(quietMicroseconds count: Int) { codec.pass(count) }

    private mutating func stopRecording() {
        guard codec.isRunning else { return }
        codec.stop()
        source?.end()
    }

    /// One microsecond of the codec: a block that is full goes to the DMA channel. What that has no
    /// room for is lost, and reported.
    public mutating func soundInMicrosecond<DMA: SoundInputDMA>(dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) {
        codec.pass(1)
        guard soundInActive, codec.wait <= 0 else { return }
        codec.fill()
        let bytes = source?.take(CodecClock.block) ?? [UInt8](repeating: Codec.silence, count: CodecClock.block)
        guard dma.soundIn(bytes, ram: &ram, interrupts: &interrupts) < bytes.count else { return }
        sound.insert(.overrun)
        interrupts |= Self.overrunIRQ
    }

    // MARK: Sound out

    public mutating func passSoundOut(quietMicroseconds count: Int) { converter.pass(count) }

    /// One microsecond of the converter: when the frames it has are played it fetches the next
    /// block through the DMA channel, and reports an underrun if there is none: bit 5 and the
    /// interrupt by which NeXT's driver learns that the last buffer has been played.
    public mutating func soundOutMicrosecond<DMA: SoundOutputDMA>(dma: inout DMA, ram: [UInt8], interrupts: inout UInt32) {
        converter.pass(1)
        guard soundOutActive, converter.wait <= 0 else { return }
        guard line.contains(.on) else { return converter.retry() }
        let range = dma.soundOut(atMost: Converter.block, ram: ram, interrupts: &interrupts)
        guard !range.isEmpty else {
            sound.insert(.underrun)
            interrupts |= Self.overrunIRQ
            return converter.retry()
        }
        converter.playFor(frames: range.count / 4)
        if sink != nil { play(dma.soundBytes(in: range, ram: ram)) }
    }

    /// Frames through the converter and the sound box to the host.
    private mutating func play(_ bytes: [UInt8]) {
        guard let sink else { return }
        var samples = converter.samples(of: bytes)
        soundBox.shape(&samples)
        sink.append(samples)
    }
}
