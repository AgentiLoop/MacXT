/// NeXT Laser Printer interface at $0200F000: four CSR bytes and a 32-bit data register
/// at +4, aliased every 16 bytes through $0200FFFF. NetBSD's next68k/include/cpu.h
/// documents the interface at $0200F000 (NEXT_P_PRINTER) and its DMA CSR at $02000090;
/// no NeXT manual for it is held by this project, so the register behaviour is what
/// NeXTSTEP drives. No printer is connected: the interface registers and transmitter
/// loopback work, commands to the printer go nowhere without power-ready, and nothing
/// is ever received from one.
/// A looped-back data request would start printer DMA, which is not modeled.
public struct Printer {
    public enum Unsupported: Error, CustomStringConvertible {
        case dataRequest
        public var description: String { "Unimplemented printer DMA data request" }
    }

    // Interrupt status bit, named in NetBSD's next68k/include/cpu.h.
    public static let interrupt: UInt32 = 0x0000_0800

    /// Offset 0–7 for addresses that decode to a printer register.
    public static func register(_ address: UInt32) -> UInt32? {
        guard (0x0200_F000..<0x0201_0000).contains(address), address & 0xF < 8 else { return nil }
        return address & 0xF
    }

    // CSR bits, as the driver uses them.
    private static let dmaOutRequest: UInt8 = 0x40, dmaOutUnderrun: UInt8 = 0x20
    private static let dmaInRequest: UInt8 = 0x04, dmaInOverrun: UInt8 = 0x02
    private static let interruptBit: UInt8 = 0x08, dataAvailable: UInt8 = 0x04, dataOverrun: UInt8 = 0x02
    private static let transmitEnable: UInt8 = 0x02, loopback: UInt8 = 0x01

    private var dma: UInt8 = 0, printer: UInt8 = 0, transmit: UInt8 = 0, commandStatus: UInt8 = 0
    private var command: UInt8 = 0
    private var data: UInt32 = 0

    public init() {}

    public mutating func readByte(_ register: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch register {
        case 0: return dma
        case 1: return printer
        case 2: return transmit
        case 3: return commandStatus
        default:
            // Reading acknowledges the received data.
            printer &= ~Self.dataAvailable
            checkInterrupt(&interrupts)
            return UInt8(truncatingIfNeeded: data >> ((7 - register) * 8))
        }
    }

    /// A byte write; one written to the data register is replicated to all four lanes
    /// one command per long write, as the driver issues them.
    public mutating func writeByte(_ value: UInt8, register: UInt32, interrupts: inout UInt32) throws {
        switch register {
        case 0:
            dma = dma & ~0x88 | value & 0x88
            if value & Self.dmaOutUnderrun != 0 { dma &= ~(Self.dmaOutUnderrun | Self.dmaOutRequest) }
            if value & Self.dmaInOverrun != 0 { dma &= ~(Self.dmaInOverrun | Self.dmaInRequest) }
            checkInterrupt(&interrupts)
        case 1:
            // The on/off bit is stored; no printer is there to power up.
            printer = value
            if value & Self.dataOverrun != 0 { printer &= ~(Self.dataOverrun | Self.dataAvailable) }
            checkInterrupt(&interrupts)
        case 2:
            let wasEnabled = transmit & Self.transmitEnable != 0
            transmit = transmit & ~3 | value & 3
            if wasEnabled && value & Self.transmitEnable == 0 { reset(interrupts: &interrupts) }
        case 3: command = value
        default: try writeData(UInt32(value) * 0x0101_0101, interrupts: &interrupts)
        }
    }

    /// The aligned long write to $0200F004 that sends one command with its data.
    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws {
        // Without loopback the command goes to the absent printer.
        guard transmit & Self.loopback != 0, transmit & Self.transmitEnable != 0 else { return }
        switch command {
        case 0xC4, 0xE7: // general purpose input, copyright message
            commandStatus = command
            data = value
            printer |= printer & Self.dataAvailable != 0 ? Self.dataOverrun : Self.dataAvailable
            setInterrupt(&interrupts)
        case 0x07: throw Unsupported.dataRequest
        case 0x0F: // data out underrun
            commandStatus = command
            dma |= Self.dmaOutUnderrun
            setInterrupt(&interrupts)
        default: break // scanner data in and unknown commands are only logged
        }
    }

    /// A board reset, and the same when the transmitter is disabled.
    public mutating func reset(interrupts: inout UInt32) {
        dma = 0; printer = 0; transmit = 0; commandStatus = 0
        command = 0; data = 0
        interrupts &= ~Self.interrupt
    }

    private mutating func setInterrupt(_ interrupts: inout UInt32) {
        printer |= Self.interruptBit
        interrupts |= Self.interrupt
    }

    private mutating func checkInterrupt(_ interrupts: inout UInt32) {
        if printer & (Self.dataAvailable | Self.dataOverrun) != 0 || dma & (Self.dmaOutUnderrun | Self.dmaInOverrun) != 0 {
            setInterrupt(&interrupts)
        } else {
            printer &= ~Self.interruptBit
            interrupts &= ~Self.interrupt
        }
    }
}
