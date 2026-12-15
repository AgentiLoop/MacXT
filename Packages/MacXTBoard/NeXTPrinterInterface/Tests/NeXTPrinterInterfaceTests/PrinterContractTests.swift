import Testing
import NeXTPrinterInterface

// Independent byte-register model of CLEANROOM_SPEC.md, sections 3.3–3.7.
private struct PrinterContract {
    var bytes = [UInt8](repeating: 0, count: 8)
    var selected: UInt8 = 0
    var interrupts: UInt32 = 0xA5A5_55A5 & ~Printer.interrupt

    mutating func line() {
        let active = bytes[1] & 0x06 != 0 || bytes[0] & 0x22 != 0
        bytes[1] = (bytes[1] & ~0x08) | (active ? 0x08 : 0)
        interrupts = (interrupts & ~Printer.interrupt) | (active ? Printer.interrupt : 0)
    }

    mutating func reset() {
        bytes = [UInt8](repeating: 0, count: 8)
        selected = 0
        interrupts &= ~Printer.interrupt
    }

    mutating func data(_ value: UInt32) -> Bool {
        guard bytes[2] == 3 else { return false }
        if selected == 7 { return true }
        if selected == 0xC4 || selected == 0xE7 {
            bytes[3] = selected
            for lane in 0..<4 {
                bytes[4 + lane] = UInt8(truncatingIfNeeded: value >> (24 - lane * 8))
            }
            bytes[1] |= bytes[1] & 4 == 0 ? 4 : 2
        } else if selected == 15 {
            bytes[3] = selected
            bytes[0] |= 0x20
        } else {
            return false
        }
        bytes[1] |= 8
        interrupts |= Printer.interrupt
        return false
    }

    mutating func write(_ register: Int, _ value: UInt8) -> Bool {
        switch register {
        case 0:
            bytes[0] = (bytes[0] & ~0x88) | (value & 0x88)
            if value & 0x20 != 0 { bytes[0] &= ~0x60 }
            if value & 2 != 0 { bytes[0] &= ~6 }
            line()
        case 1:
            bytes[1] = value & (value & 2 != 0 ? ~6 : 0xFF)
            line()
        case 2:
            let disabling = bytes[2] & 2 != 0 && value & 2 == 0
            bytes[2] = value & 3
            if disabling { reset() }
        case 3:
            selected = value
        default:
            return data(UInt32(value) * 0x0101_0101)
        }
        return false
    }

    mutating func read(_ register: Int) -> UInt8 {
        if register >= 4 {
            bytes[1] &= ~4
            line()
        }
        return bytes[register]
    }
}

private struct PrinterRig {
    var device = Printer()
    var reference = PrinterContract()
    var interrupts: UInt32 = 0xA5A5_55A5 & ~Printer.interrupt

    mutating func write(_ register: Int, _ value: UInt8) throws {
        let unsupported = reference.write(register, value)
        do {
            try device.writeByte(value, register: UInt32(register), interrupts: &interrupts)
            #expect(!unsupported)
        } catch Printer.Unsupported.dataRequest {
            #expect(unsupported)
        }
        check()
    }

    mutating func data(_ value: UInt32) throws {
        let unsupported = reference.data(value)
        do {
            try device.writeData(value, interrupts: &interrupts)
            #expect(!unsupported)
        } catch Printer.Unsupported.dataRequest {
            #expect(unsupported)
        }
        check()
    }

    mutating func read(_ register: Int) {
        #expect(device.readByte(UInt32(register), interrupts: &interrupts) == reference.read(register))
        check()
    }

    mutating func reset() {
        device.reset(interrupts: &interrupts)
        reference.reset()
        check()
    }

    func check() {
        #expect(interrupts == reference.interrupts)
        // Read copies so inspection cannot acknowledge the live device's data.
        var copy = device, expected = reference, lines = interrupts
        for register in 0..<8 {
            #expect(copy.readByte(UInt32(register), interrupts: &lines) == expected.read(register))
            #expect(lines == expected.interrupts)
        }
    }
}

@Test func printerEveryCommandAndTransmitModeMatchesContract() throws {
    for transmit in UInt8.min...UInt8.max {
        var rig = PrinterRig()
        try rig.write(2, transmit)
        for command in UInt8.min...UInt8.max {
            try rig.write(3, command)
            try rig.data(0x1234_5678)
            try rig.data(0xFEDC_BA98)
            for lane in 4..<8 { rig.read(lane) }
        }
        rig.reset()
        try rig.write(2, 3)
        try rig.data(0xFFFF_FFFF) // Reset must also clear the write-only command.
    }
}

@Test func printerEveryCSRValueMatchesContract() throws {
    for register in 0..<3 {
        for value in UInt8.min...UInt8.max {
            var rig = PrinterRig()
            try rig.write(2, 3)
            try rig.write(3, 0xC4)
            try rig.data(0x0102_0304)
            try rig.data(0xAABB_CCDD) // Both available and overrun.
            try rig.write(3, 0x0F)
            try rig.data(0) // DMA underrun coexists with receive flags.
            try rig.write(register, value)
            rig.read(7)
            try rig.write(1, 2)
            try rig.write(0, 0x22)
        }
    }
}

@Test func printerMixedTransitionsAndCopiesMatchContract() throws {
    var rig = PrinterRig()
    var random: UInt64 = 0x7092_44AB_1234_5678
    for step in 0..<16_384 {
        random = random &* 6364136223846793005 &+ 1442695040888963407
        let value = UInt8(truncatingIfNeeded: random >> 32)
        switch random & 15 {
        case 0: rig.reset()
        case 1...4: rig.read(Int((random >> 8) & 7))
        case 5: try rig.data(UInt32(truncatingIfNeeded: random >> 16))
        case 6: try rig.write(2, 3)
        case 7: try rig.write(3, [UInt8(0xC4), 0xE7, 7, 15][Int((random >> 8) & 3)])
        default: try rig.write(Int((random >> 8) & 7), value)
        }
        if step % 31 == 0 {
            var retained = rig
            rig.reset()
            try retained.write(2, 3)
            try retained.data(UInt32(truncatingIfNeeded: random))
            retained.check()
            rig.check()
        }
    }
}
