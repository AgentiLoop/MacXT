// Clean-room NeXT board glue for the Z8530 serial controller: address decode, clock byte
// and interrupt routing, written from CLEANROOM_SPEC.md (3.6) only.
// Manual: Zilog Z8530 SCC Technical Manual; NetBSD
//   sys/arch/next68k/include/cpu.h (SCC address and interrupt bit).

import Z8530

/// The NeXT board's view of its Z8530: where the chip sits in the register space, the
/// clock-select byte beside it, and the interrupt status bit that mirrors its request line.
struct SCC {
    typealias Unsupported = Z8530.SCC.Unsupported

    /// Interrupt status bit of the serial controller.
    static let interrupt: UInt32 = 0x0002_0000

    /// What a byte offset within the SCC window reaches.
    private enum Port {
        case control(channel: Int)
        case data(channel: Int)
        case clockSelect

        /// Offsets 0–3 alternate channel B / channel A (chip channel 1 / 0); 4–7 is the clock byte.
        init(_ address: UInt32) {
            let offset = Int(address & 0x1FF)
            let channel = offset & 1 == 0 ? 1 : 0
            switch offset {
            case 0, 1: self = .control(channel: channel)
            case 2, 3: self = .data(channel: channel)
            default: self = .clockSelect
            }
        }
    }

    static func contains(_ address: UInt32) -> Bool {
        (0x0201_8000...0x0201_9FFF).contains(address) && address & 0x1FF < 8
    }

    private var chip = Z8530.SCC()
    private var clockSelect: UInt8 = 0

    var transmitRequest: Bool { chip.transmitRequest }

    mutating func readByte(at address: UInt32, interrupts: inout UInt32) -> UInt8 {
        let value: UInt8
        switch Port(address) {
        case .clockSelect: return clockSelect
        case .control(let channel): value = chip.controlRead(channel)
        case .data(let channel): value = chip.dataRead(channel)
        }
        mirrorRequest(into: &interrupts)
        return value
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws {
        switch Port(address) {
        case .clockSelect:
            clockSelect = value
            return
        case .control(let channel):
            defer { mirrorRequest(into: &interrupts) }
            try chip.controlWrite(channel, value)
        case .data(let channel):
            chip.send(channel, value)
            mirrorRequest(into: &interrupts)
        }
    }

    /// A byte that SCC DMA moved from memory into the transmitter.
    mutating func transmitRequested(_ value: UInt8, interrupts: inout UInt32) {
        chip.transmitRequested(value)
        mirrorRequest(into: &interrupts)
    }

    mutating func reset(interrupts: inout UInt32) {
        chip.reset()          // a hardware reset: registers it does not define keep their values
        clockSelect = 0
        mirrorRequest(into: &interrupts)
    }

    private func mirrorRequest(into interrupts: inout UInt32) {
        interrupts = chip.interruptRequest ? interrupts | Self.interrupt : interrupts & ~Self.interrupt
    }
}
