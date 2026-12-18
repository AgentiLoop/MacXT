// The 82077 of a board with no floppy drive attached: the registers and the three commands a
// NeXT ROM and kernel use to find that out. Written from this module's CLEANROOM_SPEC.md
// (Part 6).
// Manual: Intel 82077AA CHMOS Single-Chip Floppy Disk Controller data sheet (290410-001):
//   registers SRA (0), SRB (1), DOR (2, bit 2 the reset), MSR/DSR (4: RQM $80, DIO $40; DSR
//   bit 7 the software reset), FIFO (5) and DIR/CCR (7); commands SPECIFY (03h, two bytes
//   follow), PERPENDICULAR MODE (12h, one) and CONFIGURE (13h, three; POLL is bit 4 of the
//   second). The board's control byte (8), the values the status registers read, the second
//   it takes the polling interrupt to come and what is refused are in no manual the project
//   holds (CLEANROOM_SPEC.md 6.3-6.6, [compat]).

/// The floppy controller with no drive. `Floppy` is the one with a drive.
public struct DrivelessFloppy {
    /// What the subset does not model; the consumer stops the machine.
    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        case register(UInt32)
        case command(UInt8)
        case pretrack(UInt8)

        public var description: String {
            func hex(_ byte: UInt8) -> String {
                let digits = String(byte, radix: 16, uppercase: true)
                return "$" + (digits.count < 2 ? "0" : "") + digits
            }
            switch self {
            case let .register(offset): return "Unimplemented floppy register \(offset) with no drive"
            case let .command(byte): return "Unimplemented floppy command \(hex(byte)) with no drive"
            case let .pretrack(track): return "Unimplemented floppy write precompensation track \(track)"
            }
        }
    }

    /// The board's interrupt bit: the same line as the controller with a drive.
    public static let interrupt: UInt32 = 0x80
    /// Microseconds from a reset released to the polling interrupt.
    public static let pollDelay: UInt64 = 1_000_000

    /// When the polling interrupt is due; nil when none is. The consumer calls `event` then.
    public internal(set) var deadline: UInt64?
    /// The interrupt is raised and has not been taken yet.
    public private(set) var pending = false

    private var status: UInt8 = 0
    private var output: UInt8 = 0
    /// CONFIGURE's parameter bytes so far, while they are being collected.
    private var configure: [UInt8]?
    private var specifyLeft = 0
    private var perpendicular = false

    public init() {}

    // MARK: Registers

    public mutating func read(_ offset: UInt32, interrupts: inout UInt32) throws -> UInt8 {
        switch offset {
        case 0: return pending ? 0x82 : 0x02
        case 1: return 0xC0
        case 2: return output & 0x0F
        case 4: return status
        case 5:
            status = 0x80
            acknowledge(&interrupts)
            return 0
        case 7: return 0
        case 8: return 0x04
        default: throw Unsupported.register(offset)
        }
    }

    public mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws {
        switch offset {
        case 2:
            let resetEdge = (output ^ value) & 0x04 != 0
            output = value
            guard resetEdge else { return }
            abandon(&interrupts)
            let running = value & 0x04 != 0
            deadline = running ? now + Self.pollDelay : nil
            if running { status = status & 0xBF | 0x80 }
        case 4:
            guard value & 0x80 != 0 else { return }
            abandon(&interrupts)
            status = status & 0xBF | 0x80
            deadline = now + Self.pollDelay
        case 5:
            try command(value)
            status |= 0x80
        case 7:
            break
        case 8:
            if value & 0x20 != 0 { reset(interrupts: &interrupts) }
        default:
            throw Unsupported.register(offset)
        }
    }

    /// A byte written to the FIFO: a command, or a parameter of the one being collected.
    private mutating func command(_ value: UInt8) throws {
        if perpendicular {
            perpendicular = false
            return
        }
        if specifyLeft > 0 {
            specifyLeft -= 1
            return
        }
        if var collected = configure {
            if collected.count == 2, value != 0 { throw Unsupported.pretrack(value) }
            collected.append(value)
            guard collected.count == 3 else {
                configure = collected
                return
            }
            if collected[1] & 0x10 != 0 { deadline = nil }
            configure = nil
            return
        }
        switch value {
        case 0x03: specifyLeft = 2
        case 0x12: perpendicular = true
        case 0x13: configure = []
        default: throw Unsupported.command(value)
        }
    }

    // MARK: Time and reset

    /// The polling interrupt, once `now` has reached `deadline`.
    public mutating func event(now: UInt64, interrupts: inout UInt32) {
        guard let due = deadline, now >= due else { return }
        deadline = nil
        status = status & 0xF0 | 0x80
        pending = true
        interrupts |= Self.interrupt
    }

    /// The board's reset: everything but the main status.
    public mutating func reset(interrupts: inout UInt32) {
        abandon(&interrupts)
        output = 0
        deadline = nil
    }

    private mutating func abandon(_ interrupts: inout UInt32) {
        configure = nil
        specifyLeft = 0
        perpendicular = false
        acknowledge(&interrupts)
    }

    private mutating func acknowledge(_ interrupts: inout UInt32) {
        pending = false
        interrupts &= ~Self.interrupt
    }
}
