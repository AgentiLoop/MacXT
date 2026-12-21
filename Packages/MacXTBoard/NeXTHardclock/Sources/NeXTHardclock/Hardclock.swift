// The system timer of a NeXT board: a 16-bit counter at $02016000 that counts microseconds
// down to an interrupt.
// No manual for it is held. Each rule is written from:
//   - NetBSD's next68k port: dev/clockreg.h (struct timer_reg: msb, lsb, two unused bytes,
//     csr; TIMER_REG_ENABLE $80, TIMER_REG_UPDATE $40) and next68k/clock.c (the count is
//     1000000 / hz: a "usec timer");
//   - NeXT's ROMs: the system timer test (system test codes C2, "System timer can't be set",
//     and C3, "System timer interrupt doesn't work"), Rev 3.3 v74 at $0100534E and Rev 2.5
//     v66 at $01003B98;
//   - NeXT's kernel (NeXTSTEP 3.3 /sdmach, read with its own symbols): clock_timer_init,
//     _set_timer, and the timer's interrupt routine at $0409F71C;
//   - NeXT's m68k/intr.h: I_TIMER.
// Which rule rests on which, and what was measured, is in this module's CLEANROOM_SPEC.md.

public struct Hardclock {
    /// The timer's bit of the board's interrupt status (I_TIMER).
    public static let interrupt: UInt32 = 0x2000_0000

    /// The microsecond the running counter reaches 0 at; nil while it does not count.
    public private(set) var deadline: UInt64?

    /// Bits of the control and status byte (NetBSD's names).
    private enum Control {
        static let enable: UInt8 = 0x80
        static let update: UInt8 = 0x40
    }

    /// What the two count bytes were last written with.
    private var latch: UInt16 = 0
    private var enabled = false
    /// The counter as it stood at `since`.
    private var count: UInt16 = 0
    private var since: UInt64 = 0

    public init() {}

    /// The machine's reset: stopped, and nothing counted.
    public mutating func reset() {
        self = Hardclock()
    }

    /// The register a device address selects: 0 and 1 the count's high and low byte, 4 the
    /// control and status byte.
    public static func register(_ address: UInt32) -> Int? {
        switch address &- 0x0201_6000 {
        case 0: 0
        case 1: 1
        case 4: 4
        default: nil
        }
    }

    private func counter(at now: UInt64) -> UInt16 {
        guard enabled else { return count }
        let passed = now &- since
        return passed < UInt64(count) ? count - UInt16(passed) : 0
    }

    public mutating func readByte(_ register: Int, now: UInt64, interrupts: inout UInt32) -> UInt8 {
        switch register {
        case 0: return UInt8(counter(at: now) >> 8)
        case 1: return UInt8(truncatingIfNeeded: counter(at: now))
        default:
            // Reading the byte is how the interrupt is taken back: NeXT's interrupt routine
            // does nothing else to the timer.
            interrupts &= ~Self.interrupt
            return enabled ? Control.enable : 0
        }
    }

    public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64) {
        switch register {
        case 0: latch = latch & 0x00FF | UInt16(value) << 8
        case 1: latch = latch & 0xFF00 | UInt16(value)
        default:
            // With "update" the counter takes what the count bytes hold; with "enable" it
            // counts. A counter that stands at 0 has nothing to count.
            let standing = counter(at: now)
            enabled = value & Control.enable != 0
            count = value & Control.update != 0 ? latch : standing
            since = now
            deadline = enabled && count != 0 ? now + UInt64(count) : nil
        }
    }

    /// Time has come to `now`. A counter that has reached 0 raises the interrupt, takes the
    /// count bytes' value again and goes on.
    public mutating func advance(now: UInt64, interrupts: inout UInt32) {
        guard let zero = deadline, now >= zero else { return }
        interrupts |= Self.interrupt
        count = latch
        // Catch up whole periods as MacXT2's SystemTimer.advance does, but retain
        // this timer's stopped-at-zero rule rather than treating zero as 65536.
        since = latch != 0 ? now - (now - zero) % UInt64(latch) : zero
        deadline = latch != 0 ? since + UInt64(latch) : nil
    }
}
