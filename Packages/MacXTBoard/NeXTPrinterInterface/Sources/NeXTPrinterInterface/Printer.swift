// Manual: NetBSD sys/arch/next68k/include/cpu.h (NEXT_P_PRINTER and its interrupt bit). No manual
//   for the register behaviour is held.
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md.

public struct Printer {
    public enum Unsupported: Error, CustomStringConvertible {
        case dataRequest
        public var description: String { "Unimplemented printer DMA data request" }
    }
    public static let interrupt: UInt32 = 0x0000_0800
    private var dma: UInt8 = 0
    private var printer: UInt8 = 0
    private var transmit: UInt8 = 0
    private var reply: UInt8 = 0
    private var command: UInt8 = 0
    private var data: UInt32 = 0

    public static func register(_ address: UInt32) -> UInt32? {
        guard (0x0200_F000..<0x0201_0000).contains(address), address & 15 < 8 else { return nil }
        return address & 15
    }

    public init() {}

    private mutating func refresh(interrupts: inout UInt32) {
        if printer & 6 != 0 || dma & 0x22 != 0 {
            printer |= 8
            interrupts |= Self.interrupt
        } else {
            printer &= ~8
            interrupts &= ~Self.interrupt
        }
    }

    public mutating func readByte(_ register: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch register {
        case 0: return dma
        case 1: return printer
        case 2: return transmit
        case 3: return reply
        default:
            printer &= ~4
            refresh(interrupts: &interrupts)
            return UInt8(truncatingIfNeeded: data >> ((7 - register) * 8))
        }
    }

    public mutating func writeByte(_ value: UInt8, register: UInt32, interrupts: inout UInt32) throws {
        switch register {
        case 0:
            dma = (dma & ~0x88) | (value & 0x88)
            if value & 0x20 != 0 { dma &= ~0x60 }
            if value & 2 != 0 { dma &= ~6 }
            refresh(interrupts: &interrupts)
        case 1:
            printer = value
            if value & 2 != 0 { printer &= ~6 }
            refresh(interrupts: &interrupts)
        case 2:
            let disabling = transmit & 2 != 0 && value & 2 == 0
            transmit = value & 3
            if disabling { reset(interrupts: &interrupts) }
        case 3: command = value
        default: try writeData(UInt32(value) * 0x0101_0101, interrupts: &interrupts)
        }
    }

    public mutating func writeData(_ value: UInt32, interrupts: inout UInt32) throws {
        guard transmit == 3 else { return }
        switch command {
        case 0xC4, 0xE7:
            reply = command
            data = value
            printer |= printer & 4 == 0 ? 4 : 2
        case 0x07: throw Unsupported.dataRequest
        case 0x0F:
            reply = command
            dma |= 0x20
        default: return
        }
        printer |= 8
        interrupts |= Self.interrupt
    }

    public mutating func reset(interrupts: inout UInt32) {
        self = Self()
        interrupts &= ~Self.interrupt
    }
}
