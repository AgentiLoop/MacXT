import Foundation
import EmulatorAudio

public protocol SoundOutputDMA {
    mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int>
}

/// Keyboard/mouse/sound monitor interface at $0200E000 (16 bytes, aliased through
/// $0200EFFF). NetBSD's next68k/include/cpu.h documents the interface at $0200E000
/// (NEXT_P_MON); no NeXT manual for the monitor chip is held by this project, so the
/// commands modelled are those NeXTSTEP and the ROM issue, each answer pinned by a test.
/// Non-turbo chip revision 0. Keyboard/mouse register commands answer with a
/// "no response" or a version record. Host key presses arrive through `key` and mouse
/// movement and buttons through `mouse`.
/// Sound output runs its DMA channel at the playback rate and hands the samples, with
/// the volume control applied, to `sink` for the host to play. Sound input and CODEC
/// DMA are not modeled and throw `Unsupported`.
public struct KMS {
    public init() {}
    public enum Unsupported: Error, CustomStringConvertible {
        case command(UInt8, UInt32), keyboardReset

        public var description: String {
            switch self {
            case .command(let command, let data):
                String(format: "Unimplemented KMS command $%02X (data $%08X)", command, data)
            case .keyboardReset: "Unimplemented keyboard-initiated CPU reset"
            }
        }
    }

    // Interrupt status bits, named in NetBSD's next68k/include/cpu.h.
    public static let keyMouseInterrupt: UInt32 = 0x0000_0008
    public static let monitorInterrupt: UInt32 = 0x0000_0010
    public static let soundOverrunInterrupt: UInt32 = 0x0000_0100
    public static let nmiInterrupt: UInt32 = 0x8000_0000

    private var sound: UInt8 = 0, keyMouse: UInt8 = 0, transmit: UInt8 = 0, commandStatus: UInt8 = 0
    private var command: UInt8 = 0
    private var data: UInt32 = 0
    private var keyMouseData: UInt32 = 0
    private var scratch: UInt32 = 0 // $0200E00C: plain storage.
    private var deviceAddress: UInt32 = 0
    /// Chip revision: 0 on non-turbo boards, 1 on turbo boards. Revision 1 keeps device
    /// address 0 and reports itself in version records.
    public var revision: UInt8 = 0
    private var pollMask: UInt32 = 0
    private var deviceData = [UInt32](repeating: 0, count: 16)
    public private(set) var soundOutActive = false
    // Bits $10 and $20 of the enable command: 22.05 kHz samples, each played twice or
    // followed by a zero sample.
    private var soundOutMode: UInt8 = 0
    private var soundOutWait = 0
    // The part of a microsecond, in 44,100ths, that the frames played so far ran over.
    private var soundOutRemainder = 0
    /// Receives what the guest plays: stereo frames at 44.1 kHz.
    public var sink: SoundBuffer?
    // Volume control logic: bit $10 mutes the output, bit $08 switches the de-emphasis
    // filter in, and bits 2-0 (clock, data, strobe) load 11 bits serially: three ones,
    // the channels (bit 7 right, bit 6 left) and an attenuation in steps of 2 dB, 43
    // being silence.
    private var muted = false
    private var deemphasis = false
    private var attenuation: [UInt8] = [0, 0]
    private var gain: [Double] = [1, 1]
    private var volumeShift: UInt16 = 0
    private var volumeBits = 0
    private var volumeControl: UInt8 = 0
    private var filterIn: [Double] = [0, 0]
    private var filterOut: [Double] = [0, 0]

    /// Reads one byte; `interrupts` is the board's interrupt status register.
    public mutating func readByte(at offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch offset & 0xF {
        case 0: return sound
        case 1: return keyMouse
        case 2: return transmit
        case 3: return commandStatus
        case let lane where lane < 8: return byte(of: data, lane: lane)
        case let lane where lane < 12:
            // Reading the data register acknowledges keyboard/mouse data.
            keyMouse &= ~0xC0
            interrupts &= ~Self.keyMouseInterrupt
            return byte(of: keyMouseData, lane: lane)
        case let lane: return byte(of: scratch, lane: lane)
        }
    }

    /// A byte write; a byte written to the data register is replicated to all four lanes
    /// by the bus interface.
    public mutating func writeByte(_ value: UInt8, at offset: UInt32, interrupts: inout UInt32) throws {
        switch offset & 0xF {
        case 0:
            sound = sound & ~0x88 | value & 0x88
            // The underrun clears only while sound output is stopped.
            // Sound input is never active, so its overrun clear always applies.
            if value & 0x20 != 0 && !soundOutActive { sound &= ~0x60; interrupts &= ~Self.soundOverrunInterrupt }
            if value & 0x02 != 0 { sound &= ~0x06; interrupts &= ~Self.soundOverrunInterrupt }
        case 1:
            if value & 0x20 != 0 { keyMouse &= ~0xE0; interrupts &= ~Self.keyMouseInterrupt }
            if value & 0x10 != 0 { keyMouse &= ~0x10; interrupts &= ~Self.nmiInterrupt }
            if value & 0x02 != 0 { keyMouse &= ~0x0E; interrupts &= ~Self.monitorInterrupt }
        case 2:
            if transmit & 2 != 0 && value & 2 == 0 { reset(interrupts: &interrupts) }
            transmit = transmit & ~3 | value & 3
        case 3: command = value
        case 4..<8: try writeData(UInt32(value) * 0x0101_0101, interrupts: &interrupts)
        case 8..<12: break // Read handler always returns the received record.
        case let lane:
            let shift = (15 - lane) * 8
            scratch = scratch & ~(0xFF << shift) | UInt32(value) << shift
        }
    }

    /// The aligned long write to $0200E004 that sends one command with its data.
    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws {
        data = value
        if transmit & 1 != 0 {
            try commandOut(command, value, interrupts: &interrupts)
        } else {
            try commandIn(command, value, interrupts: &interrupts)
        }
    }

    /// Board reset: idle, with revision 0 (non-turbo).
    public mutating func reset() {
        var ignored: UInt32 = 0
        reset(interrupts: &ignored)
    }

    private func byte(of word: UInt32, lane: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: word >> ((3 - lane & 3) * 8))
    }

    private mutating func reset(interrupts: inout UInt32) {
        sound = 0; keyMouse = 0; transmit = 0; commandStatus = 0
        soundOutActive = false
        command = 0; data = 0; keyMouseData = 0
        deviceAddress = 0; pollMask = 0
        deviceData = [UInt32](repeating: 0, count: 16)
        interrupts &= ~(Self.keyMouseInterrupt | Self.soundOverrunInterrupt | Self.monitorInterrupt | Self.nmiInterrupt)
    }

    /// Commands from the CPU to the interface.
    private mutating func commandIn(_ command: UInt8, _ value: UInt32, interrupts: inout UInt32) throws {
        guard transmit & 2 != 0 else { return }
        switch command {
        case 0xFF: if value == 0xFFFF_FFFF { reset(interrupts: &interrupts) }
        case 0xC6: pollMask = value
        case 0xC5: keyMouseAccess(value, interrupts: &interrupts)
        case 0xC7:
            // Analog sound out and, below, the volume control logic (speaker enable,
            // low-pass filter, serially loaded attenuation).
            // One frame, while output is on.
            if soundOutActive { play([UInt8(truncatingIfNeeded: value >> 24), UInt8(truncatingIfNeeded: value >> 16),
                                      UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]) }
        case 0xC4: volumeControlAccess(UInt8(value >> 24))
        case 0xC2 where revision > 0:
            // The whole attenuation byte at once.
            volumeShift = 0x700 | UInt16(value >> 24)
            volumeBits = 11
            storeVolume()
            volumeShift = 0; volumeBits = 0
        default:
            let kind = command & 0xC7
            if kind == 0x07 {
                if command & 0x08 != 0 {
                    // The output loop starts (or restarts) 1 µs later.
                    // Bits $10/$20 select 22.05 kHz samples doubled by repetition or zeros.
                    if !soundOutActive { filterIn = [0, 0]; filterOut = [0, 0] }
                    soundOutActive = true
                    soundOutMode = command & 0x30
                    soundOutWait = 1
                    soundOutRemainder = 0
                } else {
                    sound &= ~0x60
                    soundOutActive = false
                }
            } else if kind == 0x03 {
                guard command & 0x08 == 0 else { throw Unsupported.command(command, value) }
                // Disabling sound input, which never started, only clears its status bits.
                sound &= ~0x06
            }
            // Unknown commands are ignored; 0xC2 is one on rev 0.
        }
    }

    /// Commands from the interface to the CPU, reached through loopback.
    private mutating func commandOut(_ command: UInt8, _ value: UInt32, interrupts: inout UInt32) throws {
        guard transmit & 2 != 0 else { return }
        switch command {
        case 0xC6: try receive(value, interrupts: &interrupts)
        case 0x0F:
            commandStatus = command
            sound |= 0x20
            interrupts |= Self.soundOverrunInterrupt
        case 0xC7, 0x07: throw Unsupported.command(command, value) // CODEC in, sound-out DMA
        default: break
        }
    }

    private mutating func receive(_ value: UInt32, interrupts: inout UInt32) throws {
        switch value & 0x7000_FFFF {
        case 0x1000_A825: throw Unsupported.keyboardReset
        case 0x1000_8826, 0x1000_9026, 0x1000_9826:
            interrupts |= Self.nmiInterrupt
            return
        default: break
        }
        keyMouseData = value
        if keyMouse & 0x40 != 0 { keyMouse |= 0x20 }
        keyMouse |= 0xC0
        interrupts |= Self.keyMouseInterrupt
    }

    /// The first of the coming `soundOutMicrosecond` calls to do more than count.
    public var soundOutQuietMicroseconds: Int { max(1, soundOutWait) }

    /// `count` microseconds of the sound output loop, fewer than `soundOutQuietMicroseconds`.
    public mutating func passSoundOut(quietMicroseconds count: Int) {
        if soundOutActive { soundOutWait -= count }
    }

    /// One microsecond of the sound output loop: request
    /// the next DMA buffer, play it for as long as its frames last at 44.1 kHz, and report
    /// an underrun every 100 µs while the channel has nothing to send.
    public mutating func soundOutMicrosecond<DMA: SoundOutputDMA>(dma: inout DMA, ram: [UInt8], interrupts: inout UInt32) {
        guard soundOutActive else { return }
        soundOutWait -= 1
        guard soundOutWait <= 0 else { return }
        soundOutWait = 100
        // Nothing reaches the CPU while the interface is in reset.
        guard transmit & 2 != 0 else { return }
        commandStatus = 0x07 // sound out request
        sound |= 0x40
        let range = dma.soundOut(ram: ram, interrupts: &interrupts)
        if !range.isEmpty {
            let frames = range.count / 4 * (soundOutMode & 0x10 != 0 ? 2 : 1)
            soundOutRemainder += frames * 1_000_000
            soundOutWait = soundOutRemainder / SoundBuffer.rate
            soundOutRemainder %= SoundBuffer.rate
            play(ram[range])
        } else {
            commandStatus = 0x0F // sound out underrun
            sound |= 0x20
            interrupts |= Self.soundOverrunInterrupt
        }
    }

    // The volume control's serial interface.
    private mutating func volumeControlAccess(_ value: UInt8) {
        muted = value & 0x10 != 0
        deemphasis = value & 0x08 != 0
        if value & 0x01 != 0 {
            storeVolume()
        } else if volumeControl & 0x01 != 0 {
            volumeShift = 0; volumeBits = 0
        } else if value & 0x04 != 0 && volumeControl & 0x04 == 0 {
            volumeShift = volumeShift << 1 | (value & 0x02 != 0 ? 1 : 0)
            volumeBits += 1
        }
        volumeControl = value
    }

    // A complete attenuation word.
    private mutating func storeVolume() {
        guard volumeBits == 11, volumeShift >> 8 & 7 == 7 else { return }
        let level = min(UInt8(volumeShift & 0x3F), 43)
        for channel in 0..<2 where volumeShift & (0x40 << UInt16(channel)) != 0 {
            attenuation[channel] = level
            gain[channel] = level == 0 ? 1 : level == 43 ? 0 : pow(10, Double(level) * -0.1)
        }
    }

    private var samples: [Int16] = []

    /// Hands big-endian 16-bit stereo frames to the sink as they would sound.
    private mutating func play<Bytes: RandomAccessCollection>(_ bytes: Bytes) where Bytes.Element == UInt8, Bytes.Index == Int {
        guard let sink else { return }
        let doubles = soundOutMode & 0x10 != 0, zeroFills = soundOutMode & 0x20 != 0
        samples.removeAll(keepingCapacity: true)
        samples.reserveCapacity(bytes.count * (doubles ? 2 : 1) / 2)
        var index = bytes.startIndex
        while index + 4 <= bytes.endIndex {
            let left = Int16(bitPattern: UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]))
            let right = Int16(bitPattern: UInt16(bytes[index + 2]) << 8 | UInt16(bytes[index + 3]))
            index += 4
            for copy in 0..<(doubles ? 2 : 1) {
                for channel in 0..<2 {
                    var sample = copy == 1 && zeroFills ? 0 : Double(channel == 0 ? left : right)
                    if deemphasis {
                        // Legacy compatibility response. The hardware time constants
                        // and an independent derivation of these coefficients have not
                        // been established; do not treat this as a 50/15 µs model.
                        let output = sample * 0.45995451989513153057 + filterIn[channel] * -0.08782333709141937339
                            + filterOut[channel] * 0.62786881719628784282
                        filterIn[channel] = sample
                        filterOut[channel] = output
                        sample = output
                    }
                    sample = muted ? 0 : (sample * gain[channel]).rounded()
                    samples.append(Int16(max(-32768, min(32767, sample))))
                }
            }
        }
        sink.append(samples)
    }

    /// A host key press or release: `keycode` is the 7-bit NeXT
    /// key code and `modifiers` the seven modifier bits of a keyboard record (control,
    /// left/right shift, left/right command, left/right alternate from bit 0 up). The
    /// record is delivered only while the guest polls the keyboard's address, and
    /// a second record before the guest reads the first overruns it and is lost.
    /// The power key ($58) drives the RTC power circuit, which is not
    /// modeled, and is ignored.
    public mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool, interrupts: inout UInt32) throws {
        guard keycode != 0x58 else { return }
        let device = Int(deviceAddress & 0x0E)
        deviceData[device] = 0x8000 | UInt32(modifiers & 0x7F) << 8 | (down ? 0 : 0x80) | UInt32(keycode & 0x7F)
        // The poll mask holds six device-address nibbles in bits 31–8; any may match.
        guard transmit & 2 != 0,
              stride(from: 28, to: 4, by: -4).contains(where: { (pollMask >> $0) & 0x0F == UInt32(device) }) else { return }
        // Address byte: master device, internal poll.
        try receive(deviceData[device] | UInt32(0x10 | device) << 24, interrupts: &interrupts)
    }

    /// Host mouse movement and button state. `dx` and `dy`
    /// are host pixels, right and down positive, limited to 63 per record; the mouse
    /// reports them negated as 7-bit two's complement. Like a key record it is delivered
    /// only while the guest polls the mouse's address, the keyboard's address with bit 0 set.
    public mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool, interrupts: inout UInt32) {
        let x = UInt32(truncatingIfNeeded: -max(-63, min(63, dx))) & 0x7F
        let y = UInt32(truncatingIfNeeded: -max(-63, min(63, dy))) & 0x7F
        let device = Int(deviceAddress & 0x0E) | 1
        deviceData[device] = y << 9 | (right ? 0 : 0x100) | x << 1 | (left ? 0 : 1)
        guard transmit & 2 != 0,
              stride(from: 28, to: 4, by: -4).contains(where: { (pollMask >> $0) & 0x0F == UInt32(device) }) else { return }
        // The address byte has no master bit, so no magic key combination can match.
        try? receive(deviceData[device] | UInt32(device) << 24, interrupts: &interrupts)
    }

    /// True while the guest has not yet read the last keyboard or mouse record.
    public var recordPending: Bool { keyMouse & 0x40 != 0 }

    /// Keyboard/mouse register access; every path ends in a response record.
    private mutating func keyMouseAccess(_ value: UInt32, interrupts: inout UInt32) {
        let request = UInt8(value >> 24), argument = UInt8(truncatingIfNeeded: value >> 16)
        let device = request & 0x0F
        if request == 0x0F {
            deviceAddress = 0; pollMask = 0
            deviceData = [UInt32](repeating: 0, count: 16)
        } else if request == 0xEF {
            deviceAddress = revision == 0 ? UInt32(argument & 0x0E) : 0 // Only revision 0 keeps the address.
        } else if request & 0x10 != 0 {
            // Records carry address byte $20 (the user-poll and version records clear
            // the device bits). The magic-key check cannot match them, so try? never drops.
            switch (request & 0xE0) >> 5 {
            case 0: // User poll of the device's latest record, then a no-response record.
                try? receive(deviceData[Int(device)] | 0x2000_0000, interrupts: &interrupts)
            case 7: // Version: revision 0, device revision 1, id 1 (keyboard) or 2 (mouse).
                try? receive((device & 1 != 0 ? 0x0102 : 0x0101) | UInt32(revision) << 16 | 0x2000_0000, interrupts: &interrupts)
                return
            default: break
            }
        }
        // A user poll with no response: the invalid record.
        try? receive(UInt32(0x70) << 24, interrupts: &interrupts)
    }
}
