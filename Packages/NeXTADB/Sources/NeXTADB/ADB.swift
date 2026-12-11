/// Apple Desktop Bus controller registers at $02208000–$022080FF on turbo boards, with no
/// ADB device attached: every transmitted command times out, as on a board whose ADB
/// devices are switched off. No NeXT or Apple manual for this controller is held by this
/// project, so only the timeout path NeXTSTEP exercises is modelled, pinned by a test.
/// The registers are longs; a register that does not exist is a bus error, as is any
/// byte or word write.
public struct ADB {
    public static let interrupt: UInt32 = 0x0000_2000 // shared with the turbo video interrupt

    private var interruptStatus: UInt32 = 0
    private var interruptMask: UInt32 = 0
    private var configuration: UInt32 = 0
    private var status: UInt32 = 0
    private var command: UInt32 = 0
    private var bitCount: UInt32 = 0
    private var data: [UInt32] = [0, 0]

    public init() {}

    // Interrupt bits and status bits.
    private static let reject: UInt32 = 0x01, access: UInt32 = 0x04, busReset: UInt32 = 0x08
    private static let request: UInt32 = 0x02, timeout: UInt32 = 0x04, dataPending: UInt32 = 0x08
    private static let resetting: UInt32 = 0x10, accessing: UInt32 = 0x20, polling: UInt32 = 0x40

    public static func contains(_ address: UInt32) -> Bool { address & 0xFFFF_FF00 == 0x0220_8000 }

    /// The long at `register` ($00–$FC), or nil where there is none.
    public func readLong(_ register: UInt32) -> UInt32? {
        switch register {
        case 0x00: interruptStatus
        case 0x08: interruptMask
        case 0x18: configuration
        case 0x28: status
        case 0x30: command
        case 0x38: bitCount
        case 0x80: data[0]
        case 0x88: data[1]
        default: nil
        }
    }

    /// False where there is no register to write.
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
        case 0x80: data[0] = value
        case 0x88: data[1] = value
        default: return false
        }
        // adb_check_interrupt: the line follows the masked status whenever the interrupt
        // registers are written or the controller raises an interrupt.
        if register <= 0x10 || raised {
            interrupts = interruptStatus & interruptMask != 0 ? interrupts | Self.interrupt : interrupts & ~Self.interrupt
        }
        return true
    }

    private mutating func raise(_ bits: UInt32) {
        interruptStatus |= status & Self.polling != 0 ? bits & ~Self.access : bits
    }

    /// True when the write raised an interrupt.
    private mutating func control(_ value: UInt32) -> Bool {
        var raised = false
        if value & 0x08 != 0 { // reset the bus
            status &= ~Self.polling
            raise(Self.busReset)
            raised = true
        }
        if value & 0x04 != 0 { // transmit the command: nothing answers
            if status & (Self.resetting | Self.polling | Self.accessing) != 0 {
                raise(Self.reject)
            } else {
                status = status & ~(Self.dataPending | Self.request) | Self.timeout
                raise(Self.access)
            }
            raised = true
        }
        if value & 0x02 != 0 { status &= ~Self.polling }
        // Enabling polling never sets the polling bit ("broken in real hardware").
        if value & 0x01 != 0 && status & (Self.resetting | Self.accessing) != 0 && status & Self.polling == 0 {
            raise(Self.reject)
            raised = true
        }
        return raised
    }
}