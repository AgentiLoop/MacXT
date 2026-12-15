// NeXT laser printer interface at $0200F000, written from CLEANROOM_SPEC.md.
// No printer is ever attached. Commands only have an effect with the transmitter in
// loopback, where the ROM uses them to test the interface.

public struct Printer {
    public enum Unsupported: Error, CustomStringConvertible {
        case dataRequest
        public var description: String { "Unimplemented printer DMA data request" }
    }

    public static let interrupt: UInt32 = 0x0000_0800

    private var dmaCSR: UInt8 = 0       // $40 out request, $20 out underrun, $04 in request, $02 in overrun
    private var printerCSR: UInt8 = 0   // $08 interrupt, $04 data available, $02 data overrun
    private var transmitCSR: UInt8 = 0  // $02 enable, $01 loopback
    private var commandStatus: UInt8 = 0
    private var command: UInt8 = 0
    private var data: UInt32 = 0

    public init() {}

    /// Registers 0–7, repeated every 16 bytes up to $02010000.
    public static func register(_ address: UInt32) -> UInt32? {
        guard address >= 0x0200_F000, address < 0x0201_0000, address & 0xF < 8 else { return nil }
        return address & 0xF
    }

    public mutating func readByte(_ register: UInt32, interrupts: inout UInt32) -> UInt8 {
        if register == 0 { return dmaCSR }
        if register == 1 { return printerCSR }
        if register == 2 { return transmitCSR }
        if register == 3 { return commandStatus }
        printerCSR &= ~0x04
        updateInterrupt(&interrupts)
        return UInt8(truncatingIfNeeded: data >> ((7 - register) * 8))
    }

    public mutating func writeByte(_ value: UInt8, register: UInt32, interrupts: inout UInt32) throws {
        switch register {
        case 0:
            dmaCSR = dmaCSR & ~0x88 | value & 0x88
            if value & 0x20 != 0 { dmaCSR &= ~0x60 }
            if value & 0x02 != 0 { dmaCSR &= ~0x06 }
            updateInterrupt(&interrupts)
        case 1:
            printerCSR = value
            if value & 0x02 != 0 { printerCSR &= ~0x06 }
            updateInterrupt(&interrupts)
        case 2:
            let wasEnabled = transmitCSR & 0x02 != 0
            transmitCSR = value & 0x03
            // Turning the transmitter off resets the whole interface.
            if wasEnabled && value & 0x02 == 0 { reset(interrupts: &interrupts) }
        case 3:
            command = value
        default:
            try writeData(UInt32(value) * 0x0101_0101, interrupts: &interrupts)
        }
    }

    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws {
        guard transmitCSR & 0x03 == 0x03 else { return }
        if command == 0xC4 || command == 0xE7 {
            // General-purpose input or copyright message: the word comes straight back.
            commandStatus = command
            data = value
            printerCSR |= printerCSR & 0x04 != 0 ? 0x02 : 0x04
            raiseInterrupt(&interrupts)
        } else if command == 0x07 {
            throw Unsupported.dataRequest
        } else if command == 0x0F {
            commandStatus = command
            dmaCSR |= 0x20
            raiseInterrupt(&interrupts)
        }
    }

    public mutating func reset(interrupts: inout UInt32) {
        dmaCSR = 0
        printerCSR = 0
        transmitCSR = 0
        commandStatus = 0
        command = 0
        data = 0
        interrupts &= ~Printer.interrupt
    }

    private mutating func raiseInterrupt(_ interrupts: inout UInt32) {
        printerCSR |= 0x08
        interrupts |= Printer.interrupt
    }

    private mutating func updateInterrupt(_ interrupts: inout UInt32) {
        if printerCSR & 0x06 != 0 || dmaCSR & 0x22 != 0 {
            raiseInterrupt(&interrupts)
        } else {
            printerCSR &= ~0x08
            interrupts &= ~Printer.interrupt
        }
    }
}
