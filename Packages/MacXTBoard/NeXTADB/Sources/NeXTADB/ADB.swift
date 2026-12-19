// The Apple Desktop Bus controller of the turbo boards, at $02208000, with nothing plugged
// into the bus: the boards here have the monitor's keyboard and mouse.
// No manual for it is held. Each rule is written from NeXT's own code, which is the same in
// the Rev 3.3 v74 ROM ($0100C1B4-$0100C5xx) and in the kernel (NeXTSTEP 3.3 /sdmach, read
// with its own symbols: adb_initialize, adb_talk, adb_listen, adb_poll_keyboard, adb_watchdog
// and the routines they call at $04016D80 and $0407A0BC).
// Which rule rests on which, and what was measured, is in this module's CLEANROOM_SPEC.md.

public struct ADB {
    public enum Unsupported: Error, CustomStringConvertible {
        case control(UInt32)
        case byteWrite(UInt32)
        public var description: String {
            switch self {
            case let .control(value): "Unimplemented ADB control $" + String(value, radix: 16, uppercase: true)
            case let .byteWrite(register): "Unimplemented byte write to ADB register $" + String(register, radix: 16, uppercase: true)
            }
        }
    }

    /// The registers, longs, by their offset from $02208000.
    private enum Register {
        /// What has happened since it was last cleared; a written 1 clears a bit.
        static let events: UInt32 = 0x00
        static let mask: UInt32 = 0x08
        static let configuration: UInt32 = 0x18
        static let control: UInt32 = 0x20
        /// Bit 3: a device answered; bit 1: a device asks for service; bit 5: the bus is busy.
        static let status: UInt32 = 0x28
        static let command: UInt32 = 0x30
        /// The bits of data sent with a command or received after one.
        static let dataBits: UInt32 = 0x38
        static let data: UInt32 = 0x80
        static let moreData: UInt32 = 0x88
        static let all: [UInt32] = [events, mask, configuration, control, status, command, dataBits, data, moreData]
    }
    private enum Event {
        static let resetDone: UInt32 = 0x08
        static let commandDone: UInt32 = 0x04
    }
    private enum Control {
        static let reset: UInt32 = 0x08
        static let send: UInt32 = 0x04
        /// Written when the software has looked at what a command brought.
        static let taken: UInt32 = 0x10
    }

    private var events: UInt32 = 0

    public init() {}

    /// The register a device address lies in, by the register's offset.
    public static func register(_ address: UInt32) -> UInt32? {
        let offset = (address &- 0x0220_8000) & ~3
        return address >= 0x0220_8000 && Register.all.contains(offset) ? offset : nil
    }

    /// With no device on the bus nothing is ever received: the status, the count and the
    /// data read 0. What the software wrote to the other registers is not kept.
    public func longRead(_ register: UInt32) -> UInt32 {
        register == Register.events ? events : 0
    }

    public mutating func writeLong(_ value: UInt32, register: UInt32) throws {
        switch register {
        case Register.events:
            events &= ~value
        case Register.control:
            guard value & ~(Control.reset | Control.send | Control.taken) == 0 else { throw Unsupported.control(value) }
            if value & Control.reset != 0 { events |= Event.resetDone }
            // The command goes out and no device answers it.
            if value & Control.send != 0 { events |= Event.commandDone }
        default:
            break
        }
    }
}
