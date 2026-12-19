// The printer interface of a NeXT board, at $0200F000, with no printer connected to it.
// No manual for it is held. Each rule is written from NeXT's kernel (NeXTSTEP 3.3 /sdmach,
// read with its own symbols): lpr_send, lpr_csr_and and lpr_csr_or, which are the monitor's
// routines with this address (the interface is a second one of the kind the keyboard, mouse
// and sound use), and the printer driver's np_probe, np_attach, np_power_on, np_power_off,
// np_recv, np_getgpi and np_dev_intr.
// Which rule rests on which, and what was measured, is in this module's CLEANROOM_SPEC.md.

public struct Printer {
    public enum Unsupported: Error, CustomStringConvertible {
        case dataByte(UInt32)
        public var description: String {
            switch self {
            case let .dataByte(offset): "Unimplemented byte write to the printer data register (offset \(offset))"
            }
        }
    }

    /// Byte 1, bit 7: the printer's power, as np_power_on and np_power_off switch it.
    private var power = false
    /// Byte 2, bit 1: the line to the printer is on.
    private var lineOn = false

    public init() {}

    /// The register a device address selects: eight bytes at $0200F000.
    public static func register(_ address: UInt32) -> UInt32? {
        let offset = address &- 0x0200_F000
        return offset < 8 ? offset : nil
    }

    public mutating func reset() {
        self = Printer()
    }

    /// Nothing comes from a printer that is not there: no word received (byte 1, bits 2 and
    /// 1), no command with it (byte 3), no data (the long at 4), and the line never busy
    /// (byte 2, bits 5 to 3).
    public func readByte(_ register: UInt32) -> UInt8 {
        switch register {
        case 1: power ? 0x80 : 0
        case 2: lineOn ? 0x02 : 0
        default: 0
        }
    }

    public mutating func writeByte(_ value: UInt8, register: UInt32) throws {
        switch register {
        case 1: power = value & 0x80 != 0
        case 2: lineOn = value & 0x02 != 0
        case 4...7: throw Unsupported.dataByte(register - 4)
        default: break      // the DMA side (byte 0) and the command for the next data long (byte 3)
        }
    }

    /// A long written to the data register goes out with the command byte. It reaches no
    /// printer.
    public mutating func writeData(_ value: UInt32) {}
}
