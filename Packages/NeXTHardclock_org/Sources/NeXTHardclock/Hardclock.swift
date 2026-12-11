/// Hardclock: the 16-bit microsecond periodic timer at $02016000 (latch high, latch low)
/// and $02016004 (CSR), repeating every 8 bytes through $02017FFF. No NeXT manual for the
/// timer is held by this project, so what is below is what NeXTSTEP's clock driver and the
/// ROM's power-on test rely on, each point pinned by a test.
/// - CSR bit $80 enables the timer and bit $40 loads the counter from the latch. When it
///   reaches zero the timer raises the timer interrupt (status bit 29) and reloads
///   from the latch. Reading or writing the CSR releases the interrupt.
/// - reads of an enabled counter subtract the elapsed time from the stored
///   count each time, so repeated reads count down twice. Here a read reports the time
///   remaining and leaves the stored count alone.
public struct Hardclock {
    public static let interrupt: UInt32 = 0x2000_0000
    private static let enable: UInt8 = 0x80, load: UInt8 = 0x40

    private var csr: UInt8 = 0
    private var latch: UInt16 = 0
    private var counter: UInt16 = 0xFFFF
    private var lastTime: UInt64 = 0
    /// The time at which the count runs out, while the timer runs.
    public private(set) var deadline: UInt64?

    public init() {}

    /// Reset clears the CSR and sets the counter to $FFFF; the latch keeps its value.
    public mutating func reset() {
        csr = 0
        counter = 0xFFFF
        deadline = nil
    }

    /// The register (0, 1 or 4) an address selects, or nil outside the block.
    public static func register(_ address: UInt32) -> Int? {
        guard (0x0201_6000..<0x0201_8000).contains(address) else { return nil }
        let register = Int(address & 7)
        return [0, 1, 4].contains(register) ? register : nil
    }

    private func remaining(now: UInt64) -> UInt16 {
        guard csr & Self.enable != 0, counter != 0 else { return counter }
        let elapsed = now - lastTime
        return elapsed > UInt64(counter) ? 0 : counter - UInt16(elapsed)
    }

    public mutating func readByte(_ register: Int, now: UInt64, interrupts: inout UInt32) -> UInt8 {
        switch register {
        case 0: return UInt8(remaining(now: now) >> 8)
        case 1: return UInt8(truncatingIfNeeded: remaining(now: now))
        default:
            interrupts &= ~Self.interrupt
            return csr
        }
    }

    public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64, interrupts: inout UInt32) {
        switch register {
        case 0: latch = latch & 0x00FF | UInt16(value) << 8
        case 1: latch = latch & 0xFF00 | UInt16(value)
        default:
            let changed = csr ^ value
            let left = remaining(now: now)
            csr = value
            if value & Self.load != 0 { counter = latch }
            if value & Self.enable != 0 && (value & Self.load != 0 || changed & Self.enable != 0) {
                if counter != 0 {
                    lastTime = now
                    deadline = now + UInt64(counter)
                }
            } else if value & Self.enable == 0 && changed & Self.enable != 0 {
                counter = left
                deadline = nil
            }
            csr &= ~Self.load
            interrupts &= ~Self.interrupt
        }
    }

    /// Hardclock_Interrupt_Handler when the count runs out by `now`.
    public mutating func advance(now: UInt64, interrupts: inout UInt32) {
        guard let due = deadline, now >= due else { return }
        interrupts |= Self.interrupt
        counter = latch
        lastTime = due
        deadline = counter != 0 ? due + UInt64(counter) : nil
    }
}
