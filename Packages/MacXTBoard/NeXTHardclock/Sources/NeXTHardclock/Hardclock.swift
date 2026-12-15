// NeXT board hardclock: a 16-bit timer that counts down once per microsecond and
// raises interrupt bit 29 each time it runs out, then reloads from its latch.
//
// The timer keeps no clock of its own. Callers pass their microsecond time as `now`,
// read `deadline` to know when the count next runs out, and call `advance` then.
// The count is not decremented as time passes; it is worked out from when the
// current period began.

public struct Hardclock {
    public static let interrupt: UInt32 = 0x2000_0000

    /// When the running count reaches zero, or nil when nothing is scheduled.
    public private(set) var deadline: UInt64?

    private static let enableBit: UInt8 = 0x80
    private static let loadBit: UInt8 = 0x40

    private var csr: UInt8 = 0
    private var latch: UInt16 = 0
    private var counter: UInt16 = 0xFFFF
    private var periodStart: UInt64 = 0

    public init() {}

    /// Registers 0 (latch high), 1 (latch low) and 4 (CSR), repeated every 8 bytes
    /// from $02016000 up to, not including, $02018000.
    public static func register(_ address: UInt32) -> Int? {
        guard address >= 0x0201_6000, address < 0x0201_8000 else { return nil }
        let r = Int(address & 7)
        return r == 0 || r == 1 || r == 4 ? r : nil
    }

    public mutating func reset() {
        csr = 0
        counter = 0xFFFF
        deadline = nil
    }

    public mutating func readByte(_ register: Int, now: UInt64, interrupts: inout UInt32) -> UInt8 {
        if register == 0 { return UInt8(remaining(now) >> 8) }
        if register == 1 { return UInt8(remaining(now) & 0xFF) }
        interrupts &= ~Hardclock.interrupt
        return csr
    }

    public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64, interrupts: inout UInt32) {
        if register == 0 {
            latch = latch & 0x00FF | UInt16(value) << 8
            return
        }
        if register == 1 {
            latch = latch & 0xFF00 | UInt16(value)
            return
        }

        let enableChanged = (csr ^ value) & Hardclock.enableBit != 0
        let left = remaining(now)
        let enable = value & Hardclock.enableBit != 0
        let load = value & Hardclock.loadBit != 0
        csr = value

        if load { counter = latch }
        if enable && (load || enableChanged) {
            if counter != 0 {
                periodStart = now
                deadline = now + UInt64(counter)
            }
        } else if !enable && enableChanged {
            counter = left
            deadline = nil
        }

        csr &= ~Hardclock.loadBit
        interrupts &= ~Hardclock.interrupt
    }

    public mutating func advance(now: UInt64, interrupts: inout UInt32) {
        guard let expiry = deadline, now >= expiry else { return }
        interrupts |= Hardclock.interrupt
        counter = latch
        periodStart = expiry
        deadline = counter == 0 ? nil : expiry + UInt64(counter)
    }

    /// The count the registers show at `now`. Reading does not change it.
    private func remaining(_ now: UInt64) -> UInt16 {
        guard csr & Hardclock.enableBit != 0, counter != 0 else { return counter }
        let elapsed = now >= periodStart ? now - periodStart : 0
        return elapsed > UInt64(counter) ? 0 : counter - UInt16(elapsed)
    }
}
