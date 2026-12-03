/// NCR53C90/53C90A SCSI controller ("ESP") at $02014000 and its DMA control/FIFO status
/// bytes at $02014020/$02014021, with an empty SCSI bus: every selection times out.
/// Reference: Previous src/esp.c, src/scsi.c 994–1009, includes/esp.h, includes/scsi.h
/// and ioMemTabNEXT.c 248–269 (itomato mirror, decode mask $1E12F); emulator evidence,
/// not NeXT hardware documentation. Previous delays interrupts by a few microseconds;
/// here they are raised at once. Commands Previous aborts on, and DMA buffer flushes,
/// are not modeled (no data ever reaches the DMA buffer without a target).
struct ESP {
    enum Unsupported: Error, CustomStringConvertible {
        case command(UInt8)
        var description: String {
            if case .command(let value) = self {
                return "Unimplemented ESP command $" + String(value, radix: 16, uppercase: true)
            }
            return ""
        }
    }

    // Interrupt status bit, Previous src/sysReg.h 36.
    static let interrupt: UInt32 = 0x0000_1000

    // Status register bits and interrupt-status bits (esp.c 121–141).
    private static let statusTC: UInt8 = 0x10, statusErrors: UInt8 = 0x68, statusInt: UInt8 = 0x80
    private static let intDisconnect: UInt8 = 0x20, intIllegal: UInt8 = 0x40, intBusReset: UInt8 = 0x80
    private static let phaseStatus: UInt8 = 3

    /// Offset 0–$F or $20–$21 for addresses that decode to the SCSI block.
    static func register(_ address: UInt32) -> UInt32? {
        guard (0x0201_4000..<0x0201_6000).contains(address) else { return nil }
        let decoded = ((address - 0x0200_0000) & 0x1_E12F) - 0x1_4000
        return decoded <= 0x0F || decoded == 0x20 || decoded == 0x21 ? decoded : nil
    }

    /// The 68030 Computer has the NCR53C90; 68040 boards the NCR53C90A (configuration.c 855–910).
    private let is53C90A: Bool

    private var dmaControl: UInt8 = 0
    private var dmaStatus: UInt8 = 0
    private var transferCountWrite: (low: UInt8, high: UInt8) = (0, 0)
    private var counter: UInt32 = 0
    private var fifo: [UInt8] = []
    private var command: (current: UInt8, next: UInt8) = (0, 0)
    private var inProgress = false
    private var waiting = false
    private var status: UInt8 = 0
    private var phase: UInt8 = 0
    private var selectBusID: UInt8 = 0
    private var interruptStatus: UInt8 = 0
    private var sequenceStep: UInt8 = 0
    private var configuration: UInt8 = 0
    // Write-only registers (timeout, sync period/offset, clock conversion, test) only
    // shape timing; their stored values have no modeled effect.
    private var timing = [UInt8](repeating: 0, count: 5)
    // Previous returns the last byte written for clock conversion, test and, on the
    // 53C90A, configuration 2 (IoMem storage, not reset).
    private var latched = [UInt8](repeating: 0, count: 3)

    init(is53C90A: Bool) {
        self.is53C90A = is53C90A
        var ignored: UInt32 = 0
        hardReset(interrupts: &ignored)
    }

    /// ESP_Reset. The DMA control and status bytes are not reset, as in Previous.
    mutating func reset(interrupts: inout UInt32) {
        hardReset(interrupts: &interrupts)
    }

    mutating func readByte(at address: UInt32, interrupts: inout UInt32) throws -> UInt8 {
        switch Self.register(address)! {
        case 0x00: return UInt8(truncatingIfNeeded: counter)
        case 0x01: return UInt8(truncatingIfNeeded: counter >> 8)
        case 0x02: return fifo.isEmpty ? 0 : fifo.removeFirst()
        case 0x03: return command.current
        case 0x04: return (status & 0xF8) | (phase & 7)
        case 0x05:
            let value = interruptStatus
            if status & Self.statusInt != 0 {
                interruptStatus = 0
                status &= ~Self.statusErrors
                try lowerInterrupt(&interrupts)
            }
            return value
        case 0x06: return sequenceStep
        case 0x07: return UInt8(fifo.count)
        case 0x08: return configuration
        case 0x09, 0x0A: return latched[Int(Self.register(address)! - 9)]
        case 0x0B: return is53C90A ? latched[2] : 0 // 0 reports the older chip
        case 0x20: return dmaControl
        case 0x21: return dmaStatus
        default: return 0x01 // $0C–$0F, "confirmed for 0x0201400c"
        }
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws {
        switch Self.register(address)! {
        case 0x00: transferCountWrite.low = value
        case 0x01: transferCountWrite.high = value
        case 0x02:
            if fifo.count == 16 { fifo[15] = value; status |= 0x40 } else { fifo.append(value) }
        case 0x03: try writeCommand(value, interrupts: &interrupts)
        case 0x04: selectBusID = value
        case 0x05, 0x06, 0x07: timing[Int(Self.register(address)! - 5)] = value
        case 0x08: configuration = value
        case 0x09, 0x0A, 0x0B:
            let register = Int(Self.register(address)! - 9)
            latched[register] = value
            if register < 2 { timing[3 + register] = value }
        case 0x20:
            dmaControl = value
            if value & 0x02 != 0 { hardReset(interrupts: &interrupts) }
            if value & 0x20 != 0 {
                if status & Self.statusInt != 0 { interrupts |= Self.interrupt }
            } else {
                interrupts &= ~Self.interrupt
            }
        case 0x21: dmaStatus = value
        default: break // $0C–$0F writes are ignored.
        }
    }

    // Dual-ranked command register (esp_command_write).
    private mutating func writeCommand(_ value: UInt8, interrupts: inout UInt32) throws {
        if command.next & 0x7F == 0x02 && value & 0x7F != 0 {
            // A pending chip reset blocks other commands.
        } else {
            command.next = value
            if waiting { status |= 0x40 }
        }
        if command.next & 0x7F == 0x02 || command.next & 0x7F == 0x03 {
            try start(command.next, interrupts: &interrupts)
            return
        }
        if inProgress {
            waiting = true
        } else {
            command = (command.next, 0)
            try start(command.current, interrupts: &interrupts)
        }
    }

    private mutating func clearCommand() {
        command.current = 0
        if command.next & 0x7F != 0x02 {
            command.next = 0
            waiting = false
        }
    }

    private mutating func finishCommand(_ interrupts: inout UInt32) throws {
        inProgress = false
        if waiting {
            command = (command.next, 0)
            waiting = false
            try start(command.current, interrupts: &interrupts)
        }
    }

    private mutating func start(_ value: UInt8, interrupts: inout UInt32) throws {
        inProgress = true
        // With no target the controller is always disconnected, so initiator and target
        // commands are illegal (esp_start_command state check).
        if value & 0x70 != 0 && value & 0x40 == 0 {
            illegal(&interrupts)
            return
        }
        if value & 0x80 != 0 {
            counter = UInt32(transferCountWrite.low) | UInt32(transferCountWrite.high) << 8
            if counter == 0 { counter = 0x10000 }
            status &= ~Self.statusTC
        }
        switch value & 0x7F {
        case 0x00: try finishCommand(&interrupts)                 // NOP
        case 0x01: fifo.removeAll(); try finishCommand(&interrupts) // flush FIFO
        case 0x02: hardReset(interrupts: &interrupts)
        case 0x03:                                                // SCSI bus reset
            softReset()
            if configuration & 0x40 == 0 {
                interruptStatus = Self.intBusReset
                phase = 0
                raiseInterrupt(&interrupts)
            } else {
                try finishCommand(&interrupts)
            }
        case 0x41, 0x42:                                          // select (with ATN)
            // SCSIdisk_Select fails for every target: selection timeout.
            sequenceStep = 0
            phase = Self.phaseStatus
            interruptStatus = Self.intDisconnect
            clearCommand()
            raiseInterrupt(&interrupts)
        case 0x44: try finishCommand(&interrupts)                 // enable selection
        case 0x40, 0x43, 0x45: throw Unsupported.command(value)
        default: illegal(&interrupts)
        }
    }

    private mutating func illegal(_ interrupts: inout UInt32) {
        clearCommand()
        interruptStatus |= Self.intIllegal
        raiseInterrupt(&interrupts)
    }

    private mutating func raiseInterrupt(_ interrupts: inout UInt32) {
        guard status & Self.statusInt == 0 else { return }
        status |= Self.statusInt
        if dmaControl & 0x20 != 0 { interrupts |= Self.interrupt }
    }

    private mutating func lowerInterrupt(_ interrupts: inout UInt32) throws {
        guard status & Self.statusInt != 0 else { return }
        status &= ~Self.statusInt
        interrupts &= ~Self.interrupt
        try finishCommand(&interrupts)
    }

    private mutating func hardReset(interrupts: inout UInt32) {
        configuration &= 0x07
        fifo.removeAll()
        timing[1] = 0x05 // sync period
        timing[2] = 0    // sync offset
        timing[3] = 0x02 // clock conversion
        status &= ~(Self.statusInt | Self.statusErrors)
        interrupts &= ~Self.interrupt
        interruptStatus = 0
        softReset()
        // esp_finish_command. A chip reset stays in the second command rank, so the
        // chip accepts only NOP next (esp_command_write); nothing else can be queued.
        inProgress = false
        waiting = false
    }

    private mutating func softReset() {
        status &= ~Self.statusTC
        counter = 0
        sequenceStep = 0
        clearCommand()
    }
}
