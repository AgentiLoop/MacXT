// Clean-room implementation of the NeXT board's 16-bit microsecond hardclock,
// written from CLEANROOM_SPEC.md only.

/// The board's periodic microsecond timer. It is passive: every call that depends on
/// time is given `now` (microseconds), and `deadline` says when `advance` is next due.
public struct Hardclock {
    /// The timer's bit in the board's interrupt-status word.
    public static let interrupt: UInt32 = 0x2000_0000

    private static let enable: UInt8 = 0x80
    private static let load: UInt8 = 0x40
    private static let window: Range<UInt32> = 0x0201_6000..<0x0201_8000

    private var csr: UInt8 = 0
    private var latch: UInt16 = 0
    private var counter: UInt16 = 0xFFFF
    private var periodStart: UInt64 = 0

    /// When the count runs out while the timer runs; nil when nothing is scheduled.
    public private(set) var deadline: UInt64?

    public init() {}

    public mutating func reset() {
        csr = 0
        counter = 0xFFFF
        deadline = nil
    }

    /// Registers 0 (latch high), 1 (latch low) and 4 (CSR), repeated every 8 bytes.
    public static func register(_ address: UInt32) -> Int? {
        guard window.contains(address) else { return nil }
        let r = Int(address & 7)
        return r == 0 || r == 1 || r == 4 ? r : nil
    }

    private func remaining(now: UInt64, csr: UInt8) -> UInt16 {
        guard csr & Self.enable != 0, counter != 0 else { return counter }
        let elapsed = now &- periodStart
        return elapsed > UInt64(counter) ? 0 : counter - UInt16(elapsed)
    }

    public mutating func readByte(_ register: Int, now: UInt64, interrupts: inout UInt32) -> UInt8 {
        switch register {
        case 0: return UInt8(remaining(now: now, csr: csr) >> 8)
        case 1: return UInt8(remaining(now: now, csr: csr) & 0xFF)
        default:
            interrupts &= ~Self.interrupt
            return csr
        }
    }

    public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64, interrupts: inout UInt32) {
        switch register {
        case 0: latch = UInt16(value) << 8 | latch & 0x00FF
        case 1: latch = latch & 0xFF00 | UInt16(value)
        default:
            let changed = csr ^ value
            let left = remaining(now: now, csr: csr)
            csr = value
            let loading = value & Self.load != 0
            if loading { counter = latch }
            if value & Self.enable != 0, loading || changed & Self.enable != 0 {
                if counter != 0 {
                    periodStart = now
                    deadline = now + UInt64(counter)
                }
            } else if value & Self.enable == 0, changed & Self.enable != 0 {
                counter = left
                deadline = nil
            }
            csr &= ~Self.load
            interrupts &= ~Self.interrupt
        }
    }

    /// Ends the period that ran out by `now`, at most one per call.
    public mutating func advance(now: UInt64, interrupts: inout UInt32) {
        guard let due = deadline, now >= due else { return }
        interrupts |= Self.interrupt
        counter = latch
        periodStart = due
        deadline = counter != 0 ? due + UInt64(counter) : nil
    }
}
