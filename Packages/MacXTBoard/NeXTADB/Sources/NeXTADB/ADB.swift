// Clean-room turbo-board ADB controller, written from CLEANROOM_SPEC.md only.

/// The long registers of the ADB page, numbered by their place in it: one every eight
/// bytes from the start of the page, and the two data registers from $80.
private enum Slot: Int {
    case pending, mask, softSet, config, control, state, command, bitCount
    case dataLow = 16, dataHigh

    /// The register that begins at byte `offset` of the page, if one does.
    init?(offset: UInt32) {
        guard offset & 7 == 0 else { return nil }
        self.init(rawValue: Int(offset >> 3))
    }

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

    /// Separate inline banks omit the unused gap in the hardware register page.
    private var registers = SIMD8<UInt32>(repeating: 0)
    private var data = SIMD2<UInt32>(repeating: 0)
    private subscript(slot: Slot) -> UInt32 {
        get { slot.rawValue < 8 ? registers[slot.rawValue] : data[slot.rawValue - 16] }
        set {
            if slot.rawValue < 8 { registers[slot.rawValue] = newValue }
            else { data[slot.rawValue - 16] = newValue }
        }
    }
    private var flags: Flags {
        get { Flags(rawValue: self[.state]) }
        set { self[.state] = newValue.rawValue }
    }

    public init() {}

    public static func contains(_ address: UInt32) -> Bool { address & 0xFFFF_FF00 == 0x0220_8000 }

    public func readLong(_ register: UInt32) -> UInt32? {
        guard let slot = Slot(offset: register), slot.readable else { return nil }
        return self[slot]
    }

    public mutating func writeLong(_ value: UInt32, register: UInt32, interrupts: inout UInt32) -> Bool {
        guard let slot = Slot(offset: register), slot.writable else { return false }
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
