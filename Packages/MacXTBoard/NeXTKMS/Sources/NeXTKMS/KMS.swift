// Manual: NetBSD sys/arch/next68k/include/cpu.h (NEXT_P_MON address, interrupt bits). No manual for
//   the monitor chip is held; the modelled commands are in this package's CLEANROOM_SPEC.md.

import EmulatorAudio
import Foundation

public protocol SoundOutputDMA {
    mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int>
}

public struct KMS {
    public enum Unsupported: Error, CustomStringConvertible {
        case command(UInt8, UInt32)
        case keyboardReset
        public var description: String {
            switch self {
            case let .command(op, data): return String(format: "Unimplemented KMS command $%02X (data $%08X)", op, data)
            case .keyboardReset: return "Unimplemented keyboard-initiated CPU reset"
            }
        }
    }
    public static let keyMouseIRQ: UInt32 = 0x0000_0008
    public static let monitorIRQ: UInt32 = 0x0000_0010
    public static let overrunIRQ: UInt32 = 0x0000_0100
    public static let nmiIRQ: UInt32 = 0x8000_0000
    public var revision: UInt8 = 0
    public private(set) var soundOutActive = false
    public var sink: SoundBuffer?

    private var sound: UInt8 = 0
    private var keyboard: UInt8 = 0
    private var transmitter: UInt8 = 0
    private var status: UInt8 = 0
    private var command: UInt8 = 0
    private var data: UInt32 = 0
    private var record: UInt32 = 0
    private var scratch: UInt32 = 0
    private var address: UInt8 = 0
    private var poll: UInt32 = 0
    private var slots = [UInt32](repeating: 0, count: 16)
    private var mode: UInt8 = 0
    private var countdown = 0
    private var remainder = 0
    private var muted = false
    private var emphasis = false
    private var gains = [1.0, 1.0]
    private var lastInputs = [0.0, 0.0]
    private var lastOutputs = [0.0, 0.0]
    /// The kernel's volume keys stop at 43 steps; the size of a step is an assumption.
    private static let silentStep = 43
    private static let stepDecibels = 2.0
    private var shifter: UInt8 = 0
    private var clocked = 0
    private var pins: UInt8 = 0
    private var enabled: Bool { transmitter & 2 != 0 }

    public init() {}
    public var recordPending: Bool { keyboard & 0x40 != 0 }
    public var soundOutQuietMicroseconds: Int { max(1, countdown) }

    public mutating func readByte(at offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        let lane = offset & 15
        switch lane {
        case 0: return sound
        case 1: return keyboard
        case 2: return transmitter
        case 3: return status
        case 4...7: return UInt8(truncatingIfNeeded: data >> ((7 - lane) * 8))
        case 8...11:
            keyboard &= ~0xC0
            interrupts &= ~Self.keyMouseIRQ
            return UInt8(truncatingIfNeeded: record >> ((11 - lane) * 8))
        default: return UInt8(truncatingIfNeeded: scratch >> ((15 - lane) * 8))
        }
    }

    public mutating func writeByte(_ value: UInt8, at offset: UInt32, interrupts: inout UInt32) throws {
        let lane = offset & 15
        switch lane {
        case 0:
            sound = (sound & ~0x88) | (value & 0x88)
            if value & 0x20 != 0 && !soundOutActive {
                sound &= ~0x60
                interrupts &= ~Self.overrunIRQ
            }
            if value & 2 != 0 {
                sound &= ~6
                interrupts &= ~Self.overrunIRQ
            }
        case 1:
            if value & 0x20 != 0 { keyboard &= ~0xE0; interrupts &= ~Self.keyMouseIRQ }
            if value & 0x10 != 0 { keyboard &= ~0x10; interrupts &= ~Self.nmiIRQ }
            if value & 2 != 0 { keyboard &= ~0x0E; interrupts &= ~Self.monitorIRQ }
        case 2:
            if enabled && value & 2 == 0 { reset(interrupts: &interrupts) }
            transmitter = value & 3
        case 3: command = value
        case 4...7: try writeData(UInt32(value) * 0x0101_0101, interrupts: &interrupts)
        case 12...15:
            let shift = (15 - lane) * 8
            scratch = (scratch & ~(0xFF << shift)) | UInt32(value) << shift
        default: break
        }
    }

    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws {
        data = value
        guard enabled else { return }
        if transmitter & 1 != 0 {
            switch command {
            case 0xC6: try receive(value, interrupts: &interrupts)
            case 0x0F: underrun(&interrupts)
            case 0xC7, 0x07: throw Unsupported.command(command, value)
            default: break
            }
            return
        }
        switch command {
        case 0xFF where value == .max: reset(interrupts: &interrupts)
        case 0xC6: poll = value
        case 0xC5: try query(value, interrupts: &interrupts)
        case 0xC7:
            if soundOutActive {
                play([UInt8(value >> 24), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)])
            }
        case 0xC4: outputPins(UInt8(value >> 24))
        case 0xC2 where revision > 0: attenuate(UInt8(value >> 24))
        default:
            if command & 0xC7 == 7 {
                if command & 8 != 0 {
                    if !soundOutActive {
                        lastInputs = [0, 0]
                        lastOutputs = [0, 0]
                    }
                    soundOutActive = true
                    mode = command & 0x30
                    countdown = 1
                    remainder = 0
                } else {
                    soundOutActive = false
                    sound &= ~0x60
                }
            } else if command & 0xC7 == 3 {
                if command & 8 != 0 { throw Unsupported.command(command, value) }
                sound &= ~6
            }
        }
    }

    private func polled(_ device: UInt8) -> Bool {
        stride(from: 28, through: 8, by: -4).contains { (poll >> $0) & 15 == UInt32(device) }
    }
    public mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool, interrupts: inout UInt32) throws {
        guard keycode != 0x58 else { return }
        let device = address & 0x0E
        slots[Int(device)] = 0x8000 | UInt32(modifiers & 0x7F) << 8 | (down ? 0 : 0x80) | UInt32(keycode & 0x7F)
        if enabled && polled(device) { try receive(slots[Int(device)] | UInt32(0x10 | device) << 24, interrupts: &interrupts) }
    }
    public mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool, interrupts: inout UInt32) {
        let device = (address & 0x0E) | 1
        let x = UInt32((-max(-63, min(63, dx))) & 0x7F)
        let y = UInt32((-max(-63, min(63, dy))) & 0x7F)
        slots[Int(device)] = y << 9 | (right ? 0 : 0x100) | x << 1 | (left ? 0 : 1)
        if enabled && polled(device) { try? receive(slots[Int(device)] | UInt32(device) << 24, interrupts: &interrupts) }
    }
    private mutating func receive(_ value: UInt32, interrupts: inout UInt32) throws {
        if value & 0x7000_8080 == 0x1000_8000 {
            let modifiers = (value >> 8) & 0x7F
            let key = value & 0x7F
            if key == 0x26 && modifiers != 0 && modifiers & ~0x18 == 0 {
                interrupts |= Self.nmiIRQ
                return
            }
            if key == 0x25 && modifiers == 0x28 { throw Unsupported.keyboardReset }
        }
        record = value
        if recordPending { keyboard |= 0x20 }
        keyboard |= 0xC0
        interrupts |= Self.keyMouseIRQ
    }
    private mutating func query(_ value: UInt32, interrupts: inout UInt32) throws {
        let request = UInt8(value >> 24)
        let device = Int(request & 15)
        if request == 0x0F {
            address = 0
            poll = 0
            slots = [UInt32](repeating: 0, count: 16)
        } else if request == 0xEF {
            address = revision == 0 ? UInt8(truncatingIfNeeded: value >> 16) & 0x0E : 0
        } else if request & 0x10 != 0 && request < 0x20 {
            try receive(slots[device] | 0x2000_0000, interrupts: &interrupts)
        } else if request & 0x10 != 0 && request >= 0xE0 {
            try receive((device & 1 == 0 ? 0x0101 : 0x0102) | UInt32(revision) << 16 | 0x2000_0000, interrupts: &interrupts)
            return
        }
        try receive(0x7000_0000, interrupts: &interrupts)
    }
    private mutating func underrun(_ interrupts: inout UInt32) {
        status = 0x0F
        sound |= 0x20
        interrupts |= Self.overrunIRQ
    }
    public mutating func passSoundOut(quietMicroseconds count: Int) {
        if soundOutActive { countdown -= count }
    }
    public mutating func soundOutMicrosecond<DMA: SoundOutputDMA>(dma: inout DMA, ram: [UInt8], interrupts: inout UInt32) {
        guard soundOutActive else { return }
        countdown -= 1
        guard countdown <= 0 else { return }
        countdown = 100
        guard enabled else { return }
        status = 7
        sound |= 0x40
        let range = dma.soundOut(ram: ram, interrupts: &interrupts)
        guard !range.isEmpty else { underrun(&interrupts); return }
        let frames = (range.count / 4) * (mode & 0x10 == 0 ? 1 : 2)
        remainder += frames * 1_000_000
        countdown = remainder / 44100
        remainder %= 44100
        play(Array(ram[range]))
    }
    public mutating func reset() {
        sound = 0
        keyboard = 0
        transmitter = 0
        status = 0
        command = 0
        data = 0
        record = 0
        soundOutActive = false
        address = 0
        poll = 0
        slots = [UInt32](repeating: 0, count: 16)
    }
    private mutating func reset(interrupts: inout UInt32) {
        reset()
        interrupts &= ~(Self.keyMouseIRQ | Self.monitorIRQ | Self.overrunIRQ | Self.nmiIRQ)
    }
    /// The monitor's output pins (command $C4). Pin 4 mutes the speaker and pin 3 switches the
    /// de-emphasis filter in; pins 2, 1 and 0 are the attenuator's clock, data and load. A data
    /// bit is taken as the clock rises, and as load rises the last eight bits taken go to the
    /// attenuator. What was measured is in CLEANROOM_SPEC.md, "Sound attenuator: evidence".
    private mutating func outputPins(_ now: UInt8) {
        let rising = now & ~pins
        pins = now
        muted = now & 0x10 != 0
        emphasis = now & 8 != 0
        if rising & 4 != 0 {
            shifter = shifter << 1 | (now >> 1 & 1)
            clocked += 1
        }
        if rising & 1 != 0 {
            if clocked >= 8 { attenuate(shifter) }
            clocked = 0
        }
    }
    /// One attenuator byte: bits 7 and 6 name the channels that take the six-bit step count.
    private mutating func attenuate(_ byte: UInt8) {
        let steps = Int(byte & 63)
        let gain = steps >= Self.silentStep ? 0 : pow(10, -Double(steps) * Self.stepDecibels / 20)
        if byte & 0x40 != 0 { gains[0] = gain }
        if byte & 0x80 != 0 { gains[1] = gain }
    }
    private mutating func play(_ bytes: [UInt8]) {
        guard let sink else { return }
        var samples: [Int16] = []
        let copies = mode & 0x10 == 0 ? 1 : 2
        samples.reserveCapacity(bytes.count / 4 * copies * 2)
        let p = 2.0 * 44100.0 * 50e-6
        let z = 2.0 * 44100.0 * 15e-6
        let a = (1 + z) / (1 + p), b = (1 - z) / (1 + p), c = (p - 1) / (1 + p)
        for frame in 0..<(bytes.count / 4) {
            for copy in 0..<copies {
                for channel in 0..<2 {
                    let index = frame * 4 + channel * 2
                    let raw = Int16(bitPattern: UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1]))
                    let input = copy == 1 && mode & 0x20 != 0 ? 0.0 : Double(raw)
                    var output = input
                    if emphasis {
                        output = a * input + b * lastInputs[channel] + c * lastOutputs[channel]
                        lastInputs[channel] = input
                        lastOutputs[channel] = output
                    }
                    samples.append(muted ? 0 : Int16(max(-32768, min(32767, (output * gains[channel]).rounded()))))
                }
            }
        }
        sink.append(samples)
    }
}
