// Clean-room NeXT laser printer interface, written from CLEANROOM_SPEC.md only.

/// DMA CSR bits.
private struct DMAFlags: OptionSet {
    let rawValue: UInt8
    static let outRequest = DMAFlags(rawValue: 0x40)
    static let outUnderrun = DMAFlags(rawValue: 0x20)
    static let inRequest = DMAFlags(rawValue: 0x04)
    static let inOverrun = DMAFlags(rawValue: 0x02)
    /// The bits the guest writes directly.
    static let writable = DMAFlags(rawValue: 0x88)
}

/// Printer CSR bits.
private struct PrinterFlags: OptionSet {
    let rawValue: UInt8
    static let interrupt = PrinterFlags(rawValue: 0x08)
    static let dataAvailable = PrinterFlags(rawValue: 0x04)
    static let dataOverrun = PrinterFlags(rawValue: 0x02)
}

/// What a command looped back to the interface does.
private enum Looped {
    case answer        // general-purpose input, copyright message
    case dataRequest
    case underrun
    case nothing

    init(_ command: UInt8) {
        switch command {
        case 0xC4, 0xE7: self = .answer
        case 0x07: self = .dataRequest
        case 0x0F: self = .underrun
        default: self = .nothing
        }
    }
}

public struct Printer {
    public enum Unsupported: Error, CustomStringConvertible {
        case dataRequest
        public var description: String { "Unimplemented printer DMA data request" }
    }

    public static let interrupt: UInt32 = 0x0000_0800

    private static let transmitEnable: UInt8 = 0x02
    private static let loopback: UInt8 = 0x01

    private var dma: DMAFlags = []
    private var printer: PrinterFlags = []
    private var transmit: UInt8 = 0
    private var commandStatus: UInt8 = 0
    private var command: UInt8 = 0
    private var data: UInt32 = 0

    public init() {}

    public static func register(_ address: UInt32) -> UInt32? {
        guard (0x0200_F000..<0x0201_0000).contains(address) else { return nil }
        let offset = address & 0xF
        return offset < 8 ? offset : nil
    }

    public mutating func readByte(_ register: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch register {
        case 0: return dma.rawValue
        case 1: return printer.rawValue
        case 2: return transmit
        case 3: return commandStatus
        default:
            printer.remove(.dataAvailable)
            updateLine(&interrupts)
            return UInt8(truncatingIfNeeded: data >> ((7 - register) * 8))
        }
    }

    public mutating func writeByte(_ value: UInt8, register: UInt32, interrupts: inout UInt32) throws {
        switch register {
        case 0:
            let written = DMAFlags(rawValue: value)
            dma = dma.subtracting(.writable).union(written.intersection(.writable))
            if written.contains(.outUnderrun) { dma.subtract([.outUnderrun, .outRequest]) }
            if written.contains(.inOverrun) { dma.subtract([.inOverrun, .inRequest]) }
            updateLine(&interrupts)
        case 1:
            printer = PrinterFlags(rawValue: value)
            if printer.contains(.dataOverrun) { printer.subtract([.dataOverrun, .dataAvailable]) }
            updateLine(&interrupts)
        case 2:
            let wasOn = transmit & Self.transmitEnable != 0
            transmit = value & 0x03
            if wasOn && transmit & Self.transmitEnable == 0 { reset(interrupts: &interrupts) }
        case 3:
            command = value
        default:
            try writeData(UInt32(value) &* 0x0101_0101, interrupts: &interrupts)
        }
    }

    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws {
        // Without loopback the command goes to a printer that is not there.
        guard transmit & (Self.transmitEnable | Self.loopback) == Self.transmitEnable | Self.loopback else { return }
        switch Looped(command) {
        case .answer:
            commandStatus = command
            data = value
            printer.insert(printer.contains(.dataAvailable) ? .dataOverrun : .dataAvailable)
            raise(&interrupts)
        case .dataRequest:
            throw Unsupported.dataRequest
        case .underrun:
            commandStatus = command
            dma.insert(.outUnderrun)
            raise(&interrupts)
        case .nothing:
            break
        }
    }

    public mutating func reset(interrupts: inout UInt32) {
        self = Printer()
        interrupts &= ~Self.interrupt
    }

    private mutating func raise(_ interrupts: inout UInt32) {
        printer.insert(.interrupt)
        interrupts |= Self.interrupt
    }

    private mutating func updateLine(_ interrupts: inout UInt32) {
        if !printer.isDisjoint(with: [.dataAvailable, .dataOverrun]) || !dma.isDisjoint(with: [.outUnderrun, .inOverrun]) {
            raise(&interrupts)
        } else {
            printer.remove(.interrupt)
            interrupts &= ~Self.interrupt
        }
    }
}
