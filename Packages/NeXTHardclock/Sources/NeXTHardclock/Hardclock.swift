// NeXT board "hardclock": a 16-bit periodic timer that ticks once per microsecond.
//
// The model is lazy. Nothing counts in the background; the consumer hands in its own
// microsecond clock (`now`) and, from the published `deadline`, decides when to call
// `advance(now:interrupts:)`. Between expiries the only thing remembered is when the
// current run began and how long it was meant to last.

// MARK: - Bus ports

/// The byte ports the timer answers on, keyed by the low three address bits.
private enum Port: Int, CaseIterable {
    case reloadHigh = 0
    case reloadLow = 1
    case control = 4

    /// Every 8-byte stride of the timer's window carries the same three ports.
    static let window: ClosedRange<UInt32> = 0x0201_6000 ... 0x0201_7FFF
    static let stride: UInt32 = 8

    static func decode(_ address: UInt32) -> Port? {
        guard window ~= address else { return nil }
        return Port(rawValue: Int(address % stride))
    }

    /// Anything that is not one of the two reload halves behaves as the control port.
    static func classify(_ index: Int) -> Port {
        switch index {
        case Port.reloadHigh.rawValue: .reloadHigh
        case Port.reloadLow.rawValue: .reloadLow
        default: .control
        }
    }
}

// MARK: - Control byte

private struct ControlByte: OptionSet {
    let rawValue: UInt8

    /// The timer counts while this is set.
    static let running = ControlByte(rawValue: 1 << 7)
    /// Strobe: copy the reload value into the count. Never retained.
    static let strobe = ControlByte(rawValue: 1 << 6)

    var retained: ControlByte { subtracting(.strobe) }
}

// MARK: - One countdown run

/// A run that began at `start` holding `ticks` microseconds of count.
private struct Run {
    var start: UInt64
    var ticks: UInt16

    /// Microseconds still owed at `now`, assuming the timer is ticking.
    func owed(at now: UInt64) -> UInt16 {
        let spent = now > start ? now - start : 0
        return spent >= UInt64(ticks) ? 0 : ticks - UInt16(spent)
    }

    /// When the run hits zero, or nil if a zero-length run would never fire.
    var expiry: UInt64? { ticks == 0 ? nil : start + UInt64(ticks) }
}

// MARK: - Byte helpers

private extension UInt16 {
    var hi: UInt8 { UInt8(truncatingIfNeeded: self >> 8) }
    var lo: UInt8 { UInt8(truncatingIfNeeded: self) }

    func replacing(hi byte: UInt8) -> UInt16 { (self & 0x00FF) | UInt16(byte) << 8 }
    func replacing(lo byte: UInt8) -> UInt16 { (self & 0xFF00) | UInt16(byte) }
}

// MARK: - Timer

public struct Hardclock {
    /// Interrupt-status bit 29, owned by this timer.
    public static let interrupt: UInt32 = 1 << 29

    /// Absolute microsecond at which the running count reaches zero; nil when idle.
    public private(set) var deadline: UInt64?

    private var control: ControlByte = []
    private var reload: UInt16 = 0
    private var run = Run(start: 0, ticks: .max)

    public init() {}

    public static func register(_ address: UInt32) -> Int? {
        Port.decode(address)?.rawValue
    }

    /// Stops the timer and refills the count; the reload value and run start survive.
    public mutating func reset() {
        control = []
        run.ticks = .max
        deadline = nil
    }

    public mutating func readByte(_ register: Int, now: UInt64, interrupts: inout UInt32) -> UInt8 {
        switch Port.classify(register) {
        case .reloadHigh:
            return count(at: now).hi
        case .reloadLow:
            return count(at: now).lo
        case .control:
            interrupts &= ~Self.interrupt
            return control.rawValue
        }
    }

    public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64, interrupts: inout UInt32) {
        switch Port.classify(register) {
        case .reloadHigh:
            reload = reload.replacing(hi: value)
        case .reloadLow:
            reload = reload.replacing(lo: value)
        case .control:
            command(ControlByte(rawValue: value), now: now)
            interrupts &= ~Self.interrupt
        }
    }

    public mutating func advance(now: UInt64, interrupts: inout UInt32) {
        guard let due = deadline, due <= now else { return }
        interrupts |= Self.interrupt
        // The next run starts exactly at the old expiry so periods never drift.
        run = Run(start: due, ticks: reload)
        deadline = run.expiry
    }

    // MARK: Internals

    /// Count visible on the bus. Reading never consumes time from the run.
    private func count(at now: UInt64) -> UInt16 {
        control.contains(.running) ? run.owed(at: now) : run.ticks
    }

    private mutating func command(_ incoming: ControlByte, now: UInt64) {
        let wasRunning = control.contains(.running)
        let frozen = count(at: now)          // sampled under the outgoing settings
        let toggled = wasRunning != incoming.contains(.running)

        if incoming.contains(.strobe) { run.ticks = reload }

        switch (incoming.contains(.running), incoming.contains(.strobe) || toggled) {
        case (true, true):
            // (Re)start. A zero count leaves any existing deadline alone.
            if let expiry = Run(start: now, ticks: run.ticks).expiry {
                run.start = now
                deadline = expiry
            }
        case (false, _) where toggled:
            // Stopping: hold whatever was left, even over a freshly strobed reload.
            run.ticks = frozen
            deadline = nil
        default:
            break
        }

        control = incoming.retained
    }
}
