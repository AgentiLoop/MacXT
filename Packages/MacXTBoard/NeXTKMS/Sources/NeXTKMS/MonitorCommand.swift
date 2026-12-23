// What travels down the line to the monitor: a command byte and a long of data. Only what the
// ROMs, the kernel and the sound driver send has a meaning here; anything else is refused by
// name instead of being guessed at. CLEANROOM_SPEC.md, 3.2.

enum MonitorCommand {
    case nothing
    /// The addresses to ask for data. The one command the loopback turns round.
    case poll(UInt32)
    /// A word for a device that sends nothing back.
    case tellKeyboard
    case askRevision
    case setPins(UInt8)
    case attenuate(UInt8)
    /// One frame past the DMA channel: how the software primes a converter that reports an
    /// underrun before its channel has moved.
    case playFrame(UInt32)
    case startSound(Repetition)
    case stopSound
    case startRecording, stopRecording

    init(_ code: UInt8, data: UInt32) throws {
        let top = UInt8(data >> 24)
        switch code {
        case 0x00: self = .nothing
        case 0xC2: self = .attenuate(top)
        case 0xC4: self = .setPins(top)
        case 0xC5 where top == 0x00: self = .tellKeyboard            // its two lights
        case 0xC5 where data == 0xEF00_0000: self = .tellKeyboard    // its address
        case 0xC5 where top == 0xF0: self = .askRevision
        case 0xC6: self = .poll(data)
        case 0xC7: self = .playFrame(data)
        // Sound out, 00xxx111: bit 3 on, bit 4 each frame twice, bit 5 a zero frame for the second.
        case let code where code & 0xC7 == 0x07:
            guard code & 0x08 != 0 else { self = .stopSound; break }
            self = .startSound(code & 0x10 == 0 ? .once : code & 0x20 == 0 ? .twice : .onceThenSilence)
        // Sound in, 00xxx011: bit 3 on; the others are sound out's.
        case let code where code & 0xC7 == 0x03: self = code & 0x08 == 0 ? .stopRecording : .startRecording
        default: throw KMS.Unsupported.command(code, data)
        }
    }
}
