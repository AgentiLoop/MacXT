// Clean-room turbo-board ADB controller, written from CLEANROOM_SPEC.md only.

/// The long registers of the ADB page, by their offset within it.
private enum Slot: UInt32 {
    case pending = 0x00, mask = 0x08, softSet = 0x10, config = 0x18
    case control = 0x20, state = 0x28, command = 0x30, bitCount = 0x38
    case dataLow = 0x80, dataHigh = 0x88

    var readable: Bool { self != .softSet && self != .control }
    /// Status only changes through the control register's commands.
    var writable: Bool { self != .state }
    /// Writes here always bring the interrupt line up to date.
    var touchesLine: Bool { rawValue <= Slot.softSet.rawValue }
}

/// Bits of the interrupt-status register.
private enum Cause {
    static let reject: UInt32 = 0x01
    static let access: UInt32 = 0x04
    static let busReset: UInt32 = 0x08
}

/// Bits of the status register.
private struct Flags: OptionSet {
    let rawValue: UInt32
    static let request = Flags(rawValue: 0x02)
    static let timeout = Flags(rawValue: 0x04)
    static let dataPending = Flags(rawValue: 0x08)
    static let resetting = Flags(rawValue: 0x10)
    static let accessing = Flags(rawValue: 0x20)
    static let polling = Flags(rawValue: 0x40)
}

public struct ADB {
    public static let interrupt: UInt32 = 0x0000_2000

    /// One long per slot, indexed by offset / 8 ($80 and $88 fold onto 16 and 17): no hashing per access.
    private var cells = [UInt32](repeating: 0, count: 18)
    private subscript(slot: Slot) -> UInt32 {
        get { cells[Int(slot.rawValue >> 3)] }
        set { cells[Int(slot.rawValue >> 3)] = newValue }
    }
    private var flags: Flags {
        get { Flags(rawValue: self[.state]) }
        set { self[.state] = newValue.rawValue }
    }

    public init() {}

    public static func contains(_ address: UInt32) -> Bool { address & 0xFFFF_FF00 == 0x0220_8000 }

    public func readLong(_ register: UInt32) -> UInt32? {
        guard let slot = Slot(rawValue: register), slot.readable else { return nil }
        return self[slot]
    }

    public mutating func writeLong(_ value: UInt32, register: UInt32, interrupts: inout UInt32) -> Bool {
        guard let slot = Slot(rawValue: register), slot.writable else { return false }
        var raised = false
        switch slot {
        case .pending: self[.pending] &= ~value
        case .softSet: self[.pending] |= value
        case .bitCount: self[.bitCount] = value & 0x7F
        case .control: raised = perform(value)
        default: self[slot] = value
        }
        if slot.touchesLine || raised {
            let live = self[.pending] & self[.mask] != 0
            interrupts = live ? interrupts | Self.interrupt : interrupts & ~Self.interrupt
        }
        return true
    }

    private mutating func raise(_ causes: UInt32) {
        let allowed = flags.contains(.polling) ? causes & ~Cause.access : causes
        self[.pending] |= allowed
    }

    /// The control register's commands; true when one of them raised a cause.
    private mutating func perform(_ control: UInt32) -> Bool {
        var raised = false
        if control & 0x08 != 0 {
            flags.remove(.polling)
            raise(Cause.busReset)
            raised = true
        }
        if control & 0x04 != 0 {
            if !flags.isDisjoint(with: [.resetting, .polling, .accessing]) {
                raise(Cause.reject)
            } else {
                // Nobody on the bus answers.
                flags.subtract([.dataPending, .request])
                flags.insert(.timeout)
                raise(Cause.access)
            }
            raised = true
        }
        if control & 0x02 != 0 { flags.remove(.polling) }
        if control & 0x01 != 0, !flags.isDisjoint(with: [.resetting, .accessing]), !flags.contains(.polling) {
            raise(Cause.reject)
            raised = true
        }
        return raised
    }
}
