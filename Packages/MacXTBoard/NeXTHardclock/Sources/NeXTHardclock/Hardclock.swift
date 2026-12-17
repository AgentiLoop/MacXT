// Manual: none held: no NeXT hardware manual for this timer is held by the project; behaviour is in
//   this package's CLEANROOM_SPEC.md.

public struct Hardclock {
    public static let interrupt: UInt32 = 0x2000_0000
    public private(set) var deadline: UInt64?

    private var reload: UInt16 = 0
    private var control: UInt8 = 0
    private var period: UInt16 = .max
    private var began: UInt64 = 0

    public init() {}

    public mutating func reset() {
        control = 0
        period = .max
        deadline = nil
    }

    public static func register(_ address: UInt32) -> Int? {
        guard (0x0201_6000..<0x0201_8000).contains(address) else { return nil }
        let lane = Int(address & 7)
        return lane == 0 || lane == 1 || lane == 4 ? lane : nil
    }

    private func count(at now: UInt64) -> UInt16 {
        guard control & 0x80 != 0, period != 0 else { return period }
        let elapsed = now - began
        return elapsed >= UInt64(period) ? 0 : period - UInt16(elapsed)
    }

    public mutating func readByte(_ register: Int, now: UInt64, interrupts: inout UInt32) -> UInt8 {
        switch register {
        case 0: return UInt8(count(at: now) >> 8)
        case 1: return UInt8(truncatingIfNeeded: count(at: now))
        default:
            interrupts &= ~Self.interrupt
            return control
        }
    }

    public mutating func writeByte(_ value: UInt8, register: Int, now: UInt64, interrupts: inout UInt32) {
        switch register {
        case 0: reload = (reload & 0x00FF) | UInt16(value) << 8
        case 1: reload = (reload & 0xFF00) | UInt16(value)
        default:
            let running = control & 0x80 != 0
            let frozen = count(at: now)
            let load = value & 0x40 != 0
            control = value & ~0x40
            if load { period = reload }
            if value & 0x80 != 0 {
                if (load || !running) && period != 0 {
                    began = now
                    deadline = now + UInt64(period)
                }
            } else if running {
                period = frozen
                deadline = nil
            }
            interrupts &= ~Self.interrupt
        }
    }

    public mutating func advance(now: UInt64, interrupts: inout UInt32) {
        guard let expiry = deadline, now >= expiry else { return }
        interrupts |= Self.interrupt
        period = reload
        began = expiry
        deadline = period == 0 ? nil : expiry + UInt64(period)
    }
}
