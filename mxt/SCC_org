import Z8530

/// NeXT address decoding, clock selection and interrupt routing for the SCC.
struct SCC {
    typealias Unsupported = Z8530.SCC.Unsupported
    static let interrupt: UInt32 = 0x0002_0000
    private var chip = Z8530.SCC()
    private var clock: UInt8 = 0

    static func contains(_ address: UInt32) -> Bool {
        (0x0201_8000..<0x0201_A000).contains(address) && address & 0x1FF < 8
    }

    private func updateInterrupt(_ interrupts: inout UInt32) {
        if chip.interruptRequest { interrupts |= Self.interrupt }
        else { interrupts &= ~Self.interrupt }
    }

    mutating func reset(interrupts: inout UInt32) {
        chip.reset()
        clock = 0
        updateInterrupt(&interrupts)
    }

    mutating func readByte(at address: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch address & 0x1FF {
        case 0, 1:
            let value = chip.controlRead(address & 1 == 0 ? 1 : 0)
            updateInterrupt(&interrupts)
            return value
        case 2, 3:
            let value = chip.dataRead(address & 1 == 0 ? 1 : 0)
            updateInterrupt(&interrupts)
            return value
        default: return clock
        }
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws {
        switch address & 0x1FF {
        case 0: try chip.controlWrite(1, value)
        case 1: try chip.controlWrite(0, value)
        case 2: chip.send(1, value)
        case 3: chip.send(0, value)
        default: clock = value; return
        }
        updateInterrupt(&interrupts)
    }

    var transmitRequest: Bool { chip.transmitRequest }

    mutating func transmitRequested(_ value: UInt8, interrupts: inout UInt32) {
        chip.transmitRequested(value)
        updateInterrupt(&interrupts)
    }
}
