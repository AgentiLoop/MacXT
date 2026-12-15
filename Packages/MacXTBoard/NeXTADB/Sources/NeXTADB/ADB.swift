// Turbo-board ADB controller page at $02208000, written from CLEANROOM_SPEC.md.
// No ADB devices are attached: every bus transaction times out.

public struct ADB {
    public static let interrupt: UInt32 = 0x0000_2000

    // Interrupt-status bits.
    private static let reject: UInt32 = 0x01
    private static let access: UInt32 = 0x04
    private static let busReset: UInt32 = 0x08

    // Status bits.
    private static let request: UInt32 = 0x02
    private static let timeout: UInt32 = 0x04
    private static let dataPending: UInt32 = 0x08
    private static let resetting: UInt32 = 0x10
    private static let accessing: UInt32 = 0x20
    private static let polling: UInt32 = 0x40

    private var interruptStatus: UInt32 = 0
    private var interruptMask: UInt32 = 0
    private var configuration: UInt32 = 0
    private var status: UInt32 = 0
    private var command: UInt32 = 0
    private var bitCount: UInt32 = 0
    private var data0: UInt32 = 0
    private var data1: UInt32 = 0

    public init() {}

    public static func contains(_ address: UInt32) -> Bool {
        address & 0xFFFF_FF00 == 0x0220_8000
    }

    public func readLong(_ register: UInt32) -> UInt32? {
        switch register {
        case 0x00: return interruptStatus
        case 0x08: return interruptMask
        case 0x18: return configuration
        case 0x28: return status
        case 0x30: return command
        case 0x38: return bitCount
        case 0x80: return data0
        case 0x88: return data1
        default: return nil
        }
    }

    public mutating func writeLong(_ value: UInt32, register: UInt32, interrupts: inout UInt32) -> Bool {
        var raised = false
        switch register {
        case 0x00: interruptStatus &= ~value
        case 0x08: interruptMask = value
        case 0x10: interruptStatus |= value
        case 0x18: configuration = value
        case 0x20: raised = control(value)
        case 0x30: command = value
        case 0x38: bitCount = value & 0x7F
        case 0x80: data0 = value
        case 0x88: data1 = value
        default: return false
        }
        if register <= 0x10 || raised {
            if interruptStatus & interruptMask != 0 {
                interrupts |= ADB.interrupt
            } else {
                interrupts &= ~ADB.interrupt
            }
        }
        return true
    }

    /// Runs the control register's commands; true if any of them raised an interrupt cause.
    private mutating func control(_ bits: UInt32) -> Bool {
        var raised = false
        if bits & 0x08 != 0 {
            status &= ~ADB.polling
            raise(ADB.busReset)
            raised = true
        }
        if bits & 0x04 != 0 {
            if status & (ADB.resetting | ADB.polling | ADB.accessing) != 0 {
                raise(ADB.reject)
            } else {
                status = status & ~(ADB.dataPending | ADB.request) | ADB.timeout
                raise(ADB.access)
            }
            raised = true
        }
        if bits & 0x02 != 0 {
            status &= ~ADB.polling
        }
        if bits & 0x01 != 0, status & (ADB.resetting | ADB.accessing) != 0, status & ADB.polling == 0 {
            raise(ADB.reject)
            raised = true
        }
        return raised
    }

    private mutating func raise(_ causes: UInt32) {
        interruptStatus |= status & ADB.polling != 0 ? causes & ~ADB.access : causes
    }
}
