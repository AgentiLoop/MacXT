import EmulatorAudio
import Foundation

/// The board's sound-out DMA channel as the monitor interface sees it.
public protocol SoundOutputDMA {
    mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int>
}

/// NeXT keyboard/mouse/sound ("monitor") interface at $0200E000.
public struct KMS {
    public enum Unsupported: Error, CustomStringConvertible {
        case command(UInt8, UInt32)
        case keyboardReset

        public var description: String {
            switch self {
            case let .command(op, data):
                "Unimplemented KMS command $\(hex(UInt64(op), 2)) (data $\(hex(UInt64(data), 8)))"
            case .keyboardReset:
                "Unimplemented keyboard-initiated CPU reset"
            }
        }
    }

    public static let keyMouseInterrupt: UInt32 = 0x0000_0008
    public static let monitorInterrupt: UInt32 = 0x0000_0010
    public static let soundOverrunInterrupt: UInt32 = 0x0000_0100
    public static let nmiInterrupt: UInt32 = 0x8000_0000

    public var revision: UInt8 = 0
    public private(set) var soundOutActive = false
    public var sink: SoundBuffer?

    // MARK: Register file

    /// The four CSR bytes, addressed by offset 0–3.
    private struct Controls {
        var sound: UInt8 = 0
        var keyMouse: UInt8 = 0
        var transmit: UInt8 = 0
        var status: UInt8 = 0

        var enabled: Bool { transmit & 2 != 0 }
        var loopback: Bool { transmit & 1 != 0 }

        // A switch, not an array built on every CSR read.
        subscript(_ index: Int) -> UInt8 {
            switch index {
            case 0: sound
            case 1: keyMouse
            case 2: transmit
            default: status
            }
        }
    }

    private var csr = Controls()
    private var command: UInt8 = 0
    private var data: UInt32 = 0
    private var record: UInt32 = 0
    private var scratch: UInt32 = 0

    // MARK: Devices

    private var deviceAddress: UInt8 = 0
    private var pollMask: UInt32 = 0
    private var devices = [UInt32](repeating: 0, count: 16)

    // MARK: Sound

    private var soundMode: UInt8 = 0
    private var wait = 0
    private var remainder = 0
    private var volume = VolumeControl()
    private var filters = [Deemphasis(), Deemphasis()]

    public init() {}

    public var recordPending: Bool { csr.keyMouse & 0x40 != 0 }
    public var soundOutQuietMicroseconds: Int { max(1, wait) }

    // MARK: Bus access

    public mutating func readByte(at offset: UInt32, interrupts: inout UInt32) -> UInt8 {
        let o = Int(offset & 0xF)
        switch o >> 2 {
        case 0: return csr[o]
        case 1: return lane(data, o & 3)
        case 2:
            csr.keyMouse &= ~0xC0
            interrupts &= ~Self.keyMouseInterrupt
            return lane(record, o & 3)
        default: return lane(scratch, o & 3)
        }
    }

    public mutating func writeByte(_ value: UInt8, at offset: UInt32, interrupts: inout UInt32) throws {
        let o = Int(offset & 0xF)
        switch o {
        case 0:
            csr.sound = csr.sound & ~0x88 | value & 0x88
            if value & 0x20 != 0, !soundOutActive { clear(&csr.sound, 0x60, Self.soundOverrunInterrupt, &interrupts) }
            if value & 0x02 != 0 { clear(&csr.sound, 0x06, Self.soundOverrunInterrupt, &interrupts) }
        case 1:
            if value & 0x20 != 0 { clear(&csr.keyMouse, 0xE0, Self.keyMouseInterrupt, &interrupts) }
            if value & 0x10 != 0 { clear(&csr.keyMouse, 0x10, Self.nmiInterrupt, &interrupts) }
            if value & 0x02 != 0 { clear(&csr.keyMouse, 0x0E, Self.monitorInterrupt, &interrupts) }
        case 2:
            if csr.enabled, value & 2 == 0 { reset(&interrupts) }
            csr.transmit = value & 3
        case 3:
            command = value
        case 4...7:
            try writeData(UInt32(value) &* 0x0101_0101, interrupts: &interrupts)
        case 12...15:
            let shift = UInt32(24 - 8 * (o - 12))
            scratch = scratch & ~(0xFF << shift) | UInt32(value) << shift
        default:
            break
        }
    }

    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws {
        data = value
        guard csr.enabled else { return }
        if csr.loopback {
            try loopback(&interrupts)
        } else {
            try fromCPU(&interrupts)
        }
    }

    public mutating func reset() {
        var discarded: UInt32 = 0
        reset(&discarded)
    }

    private mutating func reset(_ interrupts: inout UInt32) {
        csr = Controls()
        soundOutActive = false
        command = 0
        data = 0
        record = 0
        deviceAddress = 0
        pollMask = 0
        devices = Array(repeating: 0, count: 16)
        interrupts &= ~(Self.keyMouseInterrupt | Self.soundOverrunInterrupt | Self.monitorInterrupt | Self.nmiInterrupt)
    }

    private func clear(_ register: inout UInt8, _ bits: UInt8, _ line: UInt32, _ interrupts: inout UInt32) {
        register &= ~bits
        interrupts &= ~line
    }

    // MARK: Commands

    private mutating func fromCPU(_ interrupts: inout UInt32) throws {
        let top = UInt8(data >> 24)
        switch command {
        case 0xFF where data == 0xFFFF_FFFF: reset(&interrupts)
        case 0xC6: pollMask = data
        case 0xC5: try deviceAccess(&interrupts)
        case 0xC7: if soundOutActive { play(bytes(of: data)[...]) }
        case 0xC4: volume.control(top)
        case 0xC2 where revision > 0: volume.direct(top)
        case let op where op & 0xC7 == 0x07:
            if op & 0x08 != 0 {
                if !soundOutActive { filters = [Deemphasis(), Deemphasis()] }
                soundOutActive = true
                soundMode = op & 0x30
                wait = 1
                remainder = 0
            } else {
                csr.sound &= ~0x60
                soundOutActive = false
            }
        case let op where op & 0xC7 == 0x03:
            if op & 0x08 != 0 { throw Unsupported.command(op, data) }
            csr.sound &= ~0x06
        default:
            break
        }
    }

    private mutating func loopback(_ interrupts: inout UInt32) throws {
        switch command {
        case 0xC6: try receive(data, &interrupts)
        case 0x0F: underrun(&interrupts)
        case 0xC7, 0x07: throw Unsupported.command(command, data)
        default: break
        }
    }

    private mutating func underrun(_ interrupts: inout UInt32) {
        csr.status = 0x0F
        csr.sound |= 0x20
        interrupts |= Self.soundOverrunInterrupt
    }

    private mutating func deviceAccess(_ interrupts: inout UInt32) throws {
        let request = UInt8(data >> 24)
        let argument = UInt8(truncatingIfNeeded: data >> 16)
        let device = Int(request & 0xF)
        switch request {
        case 0x0F:
            deviceAddress = 0
            pollMask = 0
            devices = Array(repeating: 0, count: 16)
        case 0xEF:
            deviceAddress = revision == 0 ? argument & 0x0E : 0
        case _ where request & 0x10 != 0 && request >> 5 == 0:
            try receive(devices[device] | 0x2000_0000, &interrupts)
        case _ where request & 0x10 != 0 && request >> 5 == 7:
            let version: UInt32 = device & 1 == 1 ? 0x0102 : 0x0101
            try receive(version | UInt32(revision) << 16 | 0x2000_0000, &interrupts)
            return
        default:
            break
        }
        try receive(0x7000_0000, &interrupts)
    }

    // MARK: Keyboard and mouse records

    /// The two key presses the interface acts on itself instead of passing a record on.
    private enum Combination { case monitor, restart }

    /// Command-` (either Command key or both, nothing else held) asks for the NMI monitor;
    /// left Command and left Alternate with the keypad's * restarts the machine.
    private func combination(in record: UInt32) -> Combination? {
        let fromKeyboard = record >> 28 & 7 == 1, valid = record & 0x8000 != 0, pressed = record & 0x80 == 0
        guard fromKeyboard, valid, pressed else { return nil }
        let leftCommand: UInt32 = 0x08, rightCommand: UInt32 = 0x10, leftAlternate: UInt32 = 0x20
        let held = record >> 8 & 0x7F
        switch record & 0x7F {
        case 0x26 where held != 0 && held & ~(leftCommand | rightCommand) == 0: return .monitor
        case 0x25 where held == leftCommand | leftAlternate: return .restart
        default: return nil
        }
    }

    private mutating func receive(_ value: UInt32, _ interrupts: inout UInt32) throws {
        switch combination(in: value) {
        case .restart?: throw Unsupported.keyboardReset
        case .monitor?:
            interrupts |= Self.nmiInterrupt
            return
        case nil: break
        }
        record = value
        if recordPending { csr.keyMouse |= 0x20 }
        csr.keyMouse |= 0xC0
        interrupts |= Self.keyMouseInterrupt
    }

    private func polls(_ device: Int) -> Bool {
        stride(from: 28, through: 8, by: -4).contains { Int(pollMask >> UInt32($0) & 0xF) == device }
    }

    public mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool, interrupts: inout UInt32) throws {
        guard keycode != 0x58 else { return }
        let d = Int(deviceAddress & 0x0E)
        devices[d] = 0x8000 | UInt32(modifiers & 0x7F) << 8 | (down ? 0 : 0x80) | UInt32(keycode & 0x7F)
        if csr.enabled, polls(d) {
            try receive(devices[d] | UInt32(0x10 | d) << 24, &interrupts)
        }
    }

    public mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool, interrupts: inout UInt32) {
        func motion(_ delta: Int) -> UInt32 { UInt32(truncatingIfNeeded: -min(max(delta, -63), 63)) & 0x7F }
        let d = Int(deviceAddress & 0x0E) | 1
        devices[d] = motion(dy) << 9 | (right ? 0 : 0x100) | motion(dx) << 1 | (left ? 0 : 1)
        if csr.enabled, polls(d) {
            try? receive(devices[d] | UInt32(d) << 24, &interrupts)
        }
    }

    // MARK: Sound output

    public mutating func passSoundOut(quietMicroseconds count: Int) {
        if soundOutActive { wait -= count }
    }

    public mutating func soundOutMicrosecond<DMA: SoundOutputDMA>(dma: inout DMA, ram: [UInt8], interrupts: inout UInt32) {
        guard soundOutActive else { return }
        wait -= 1
        guard wait <= 0 else { return }
        wait = 100
        guard csr.enabled else { return }
        csr.status = 0x07
        csr.sound |= 0x40
        let range = dma.soundOut(ram: ram, interrupts: &interrupts)
        guard !range.isEmpty else { return underrun(&interrupts) }
        let frames = range.count / 4 * (soundMode & 0x10 != 0 ? 2 : 1)
        remainder += frames * 1_000_000
        (wait, remainder) = remainder.quotientAndRemainder(dividingBy: SoundBuffer.rate)
        play(ram[range])
    }

    /// Takes the samples in place: no copy of the buffer, no array per frame. The volume and
    /// filter settings are read once per buffer and the filters run in locals; each channel
    /// still sees its samples in the same order, so the output is the same sample for sample.
    private mutating func play(_ bytes: ArraySlice<UInt8>) {
        guard let sink else { return }
        let copies = soundMode & 0x10 != 0 ? 2 : 1
        let silenceRepeat = soundMode & 0x20 != 0
        let frames = bytes.count / 4
        guard frames > 0 else { return sink.append([]) }
        let (deemphasis, muted) = (volume.deemphasis, volume.muted)
        if muted && !deemphasis {
            sink.append([Int16](repeating: 0, count: frames * 2 * copies))
            return
        }
        let (leftGain, rightGain) = (volume.gain[0], volume.gain[1])
        var (leftFilter, rightFilter) = (filters[0], filters[1])
        @inline(__always) func level(_ x: Double, _ gain: Double) -> Int16 {
            Int16(min(max(muted ? 0 : (x * gain).rounded(), -32768), 32767))
        }
        let out = [Int16](unsafeUninitializedCapacity: frames * 2 * copies) { slots, made in
            bytes.withUnsafeBufferPointer { source in
                func sample(_ at: Int) -> Double { Double(Int16(bitPattern: UInt16(source[at]) << 8 | UInt16(source[at + 1]))) }
                if !deemphasis && !muted && leftGain == 1 && rightGain == 1 && copies == 1 {
                    for i in 0..<frames * 2 {
                        slots[i] = Int16(bitPattern: UInt16(source[2 * i]) << 8 | UInt16(source[2 * i + 1]))
                    }
                    made = frames * 2
                    return
                }
                var o = 0
                for frame in 0..<frames {
                    let left = sample(4 * frame), right = sample(4 * frame + 2)
                    for copy in 0..<copies {
                        var (l, r) = copy == 1 && silenceRepeat ? (0.0, 0.0) : (left, right)
                        if deemphasis {
                            l = leftFilter.apply(l)
                            r = rightFilter.apply(r)
                        }
                        slots[o] = level(l, leftGain)
                        slots[o + 1] = level(r, rightGain)
                        o += 2
                    }
                }
                made = o
            }
        }
        if deemphasis { (filters[0], filters[1]) = (leftFilter, rightFilter) }
        sink.append(out)
    }
}

// MARK: - Helpers

/// The serial volume chip: an 11-bit word clocked in on rising clock edges, latched by the strobe.
private struct VolumeControl {
    var muted = false
    var deemphasis = false
    var attenuation = [0, 0]
    var gain = [1.0, 1.0]
    private var shift: UInt16 = 0
    private var count = 0
    private var priorControl: UInt8 = 0

    mutating func control(_ v: UInt8) {
        muted = v & 0x10 != 0
        deemphasis = v & 0x08 != 0
        if v & 1 != 0 {
            latch()
        } else if priorControl & 1 != 0 {
            (shift, count) = (0, 0)
        } else if v & 4 != 0, priorControl & 4 == 0 {
            shift = shift << 1 | UInt16(v >> 1 & 1)
            count += 1
        }
        priorControl = v
    }

    mutating func direct(_ byte: UInt8) {
        shift = 0x700 | UInt16(byte)
        count = 11
        latch()
        (shift, count) = (0, 0)
    }

    private mutating func latch() {
        guard count == 11, shift & 0x700 == 0x700 else { return }
        let level = min(Int(shift & 0x3F), 43)
        for channel in 0..<2 where shift & (0x40 << UInt16(channel)) != 0 {
            attenuation[channel] = level
            gain[channel] = switch level {
            case 0: 1
            case 43: 0
            default: pow(10, -0.1 * Double(level))
            }
        }
    }
}

/// One channel of de-emphasis: the compact-disc curve, a first-order shelf (1 + 15 µs·s) /
/// (1 + 50 µs·s), put through the bilinear transform at the output rate. The gain is 1 at
/// DC and 15/50 at half the sampling rate.
private struct Deemphasis {
    private static let pole = 2 * Double(SoundBuffer.rate) * 50e-6
    private static let zero = 2 * Double(SoundBuffer.rate) * 15e-6
    private static let direct = (1 + zero) / (1 + pole)
    private static let delayed = (1 - zero) / (1 + pole)
    private static let feedback = (pole - 1) / (1 + pole)

    private var x1 = 0.0
    private var y1 = 0.0

    mutating func apply(_ x: Double) -> Double {
        let y = Self.direct * x + Self.delayed * x1 + Self.feedback * y1
        (x1, y1) = (x, y)
        return y
    }
}

private func lane(_ long: UInt32, _ index: Int) -> UInt8 {
    UInt8(truncatingIfNeeded: long >> UInt32(24 - 8 * index))
}

private func bytes(of long: UInt32) -> [UInt8] {
    (0..<4).map { lane(long, $0) }
}

private func hex(_ value: UInt64, _ width: Int) -> String {
    let text = String(value, radix: 16, uppercase: true)
    return String(repeating: "0", count: max(0, width - text.count)) + text
}
