import NeXTOpticalController
import NeXTTurboMemoryController
import NeXTPrinterInterface
import NeXTADB
import NeXTHardclock
import MB8795Ethernet
import NCR53C90

enum BoardRegisterIO {
    private static func tmcRegister(_ address: UInt32, board: BoardRegisters) -> UInt32? { board.turbo ? TMC.register(address) : nil }

    /// 0–3 for the RAMDAC and 4–6 for the color video bytes; nil elsewhere or on monochrome.
    /// A turbo board has only the RAMDAC, every four bytes from $0201C000 through $0201DFFF
    /// — the turbo boards moved it there from the $02018100 of the other colour boards.
    private static func colorRegister(_ address: UInt32, board: BoardRegisters) -> Int? {
        guard board.color else { return nil }
        if board.turbo { return (0x0201_C000..<0x0201_E000).contains(address) ? Int(address & 3) : nil }
        guard (0x0201_8000..<0x0201_A000).contains(address) else { return nil }
        switch (address - 0x0200_0000) & 0x1_E1FF {
        case 0x1_8100...0x1_8103: return Int(address & 3)
        case 0x1_8180: return 4
        case 0x1_8190: return 5
        case 0x1_8198: return 6
        default: return nil
        }
    }

    static func contains(_ address: UInt32, board: BoardRegisters) -> Bool {
        (0x0200_C000..<0x0200_C004).contains(address)
            || (0x0200_C800..<0x0200_C804).contains(address)
            || (0x0200_D000..<0x0200_D004).contains(address)
            || (0x0200_7000..<0x0200_7004).contains(address)
            || (0x0200_7800..<0x0200_7804).contains(address)
            || (0x0200_6010..<0x0200_6015).contains(address)
            || (0x0201_0000..<0x0201_0004).contains(address)
            || OpticalController.register(address) != nil
            || (0x0200_8000..<0x0200_A000).contains(address)
            || (0x0200_E000..<0x0200_F000).contains(address)
            || Printer.register(address) != nil
            || SCC.contains(address)
            || colorRegister(address, board: board) != nil
            || tmcRegister(address, board: board) != nil
            || (board.turbo && ADB.contains(address))
            || floppyRegister(address) != nil
            || ESP.register(address) != nil
            || Ethernet.register(address, turbo: board.turbo) != nil
            || Hardclock.register(address) != nil
            || (0x0201_A000..<0x0201_C000).contains(address)
            || (board.model == .m68040 && !board.turbo && ((0x020C_0000..<0x020C_0040).contains(address)
                || (0x820C_0000..<0x820C_0040).contains(address)))
    }

    /// Offset 0–8 within the floppy block for addresses that decode to it.
    private static func floppyRegister(_ address: UInt32) -> UInt32? {
        guard (0x0201_4000..<0x0201_6000).contains(address) else { return nil }
        let decoded = (address - 0x0200_0000) & 0x1_E12F
        return (0x1_4100...0x1_4108).contains(decoded) ? decoded - 0x1_4100 : nil
    }

    static func readByte(at address: UInt32, board: inout BoardRegisters) throws -> UInt8 {
        guard contains(address, board: board) else { throw MachineError.unmapped(address, write: false) }
        if let register = floppyRegister(address), var drive = board.floppy {
            defer { board.floppy = drive }
            // Reserved-register identity: see the same registers without a drive below.
            switch register {
            case 3: return board.turbo ? (board.color ? 0x03 : 0) : 0x03
            case 6: return board.turbo ? (board.color ? 0xC0 : 0xF0) : 0x41
            default: return drive.read(register, interrupts: &board.interruptStatus)
            }
        }
        if let register = floppyRegister(address) {
            // floppy_stat_read: no media ID; the drive-ID bit reports "no drive" except
            // on the 68030 Computer, where the absent 82077 bus-errors instead.
            if register == 8 { return board.isCube030 ? 0 : 0x04 }
            if board.isCube030 { throw NeXTBusError(address: address, write: false) }
            // A cold, disconnected controller, as the ROM probes it before any drive is
            // selected. Intel's datasheet gives the register set (§2.1); what a NeXT board
            // answers with nothing attached is the board's own, and `FloppyConfigureTests`
            // and the four boots are what hold these values in place.
            // Only disconnected CONFIGURE, SPECIFY and PERPENDICULAR are supported.
            switch register {
            case 0: return board.floppyInterrupt ? 0x82 : 0x02
            case 1: return 0xC0 // status B fixed high bits
            case 2: return board.floppyDOR & 0x0F // no connected motors
            case 7: return 0 // digital input
            // Reserved-register identity, which the ROM uses to tell the boards apart: turbo boards answer
            // by machine, the station with 3 (color) and $C0, the cube with 0 and $F0.
            case 3: return board.turbo ? (board.color ? 0x03 : 0) : 0x03
            case 4: return board.floppyMainStatus
            case 5:
                // Empty FIFO reads return zero and leave the controller ready.
                board.floppyMainStatus = 0x80
                board.floppyInterrupt = false
                board.interruptStatus &= ~0x80
                return 0
            case 6: return board.turbo ? (board.color ? 0xC0 : 0xF0) : 0x41
            default: throw MachineError.unmapped(address, write: false)
            }
        }
        if (0x0200_8000..<0x0200_A000).contains(address) {
            // DSP host port, eight bytes repeating (NetBSD cpu.h NEXT_P_DSP; decode
            // mask $1E007).
            let value = board.dspBoard.readHostPort(address)
            board.updateDSPInterrupt()
            return value
        }
        if let register = Printer.register(address) {
            return board.printer.readByte(register, interrupts: &board.interruptStatus)
        }
        if ESP.register(address) != nil {
            return try board.esp.readByte(at: address, interrupts: &board.interruptStatus)
        }
        if Ethernet.register(address, turbo: board.turbo) != nil {
            do {
                return try board.ethernet.readByte(at: address, savedNibble: board.dma.ethernetSavedNibble)
            } catch let error as MB8795Ethernet.Ethernet.BusError {
                throw NeXTBusError(address: error.address, write: error.write)
            }
        }
        if (0x0201_A000..<0x0201_C000).contains(address) {
            let lane = Int(address & 3)
            if lane == 0 {
                let count = UInt32(truncatingIfNeeded: board.microseconds - board.eventCounterStart) & 0xF_FFFF
                for byte in board.eventCounter.indices { board.eventCounter[byte] = UInt8(truncatingIfNeeded: count >> (24 - 8 * byte)) }
            }
            return board.eventCounter[lane]
        }
        if let register = Hardclock.register(address) {
            return board.hardclock.readByte(register, now: board.microseconds, interrupts: &board.interruptStatus)
        }
        if let register = OpticalController.register(address) { return board.optical.readByte(register) }
        if board.turbo && ADB.contains(address) {
            guard let value = board.adb.readLong(address & 0xFC) else { throw NeXTBusError(address: address, write: false) }
            return UInt8(truncatingIfNeeded: value >> ((3 - (address & 3)) * 8))
        }
        if let offset = tmcRegister(address, board: board) { return board.tmc.readByte(offset) }
        if let register = colorRegister(address, board: board) {
            return register < 4 ? board.ramdac.readByte(UInt32(register)) : board.colorVideo[register - 4]
        }
        switch address {
        case 0x0200_E000..<0x0200_F000:
            return board.kms.readByte(at: address, interrupts: &board.interruptStatus)
        case 0x0201_8000..<0x0201_A000:
            return board.scc.readByte(at: address, interrupts: &board.interruptStatus)
        case 0x0201_0000..<0x0201_0004:
            return board.brightness[Int(address - 0x0201_0000)]
        case 0x0200_6010..<0x0200_6015:
            return board.memoryTiming[Int(address - 0x0200_6010)]
        case 0x0200_7000..<0x0200_7004:
            return UInt8(truncatingIfNeeded: board.interruptStatus >> ((3 - (address - 0x0200_7000)) * 8))
        case 0x0200_7800..<0x0200_7804:
            let mask = board.turbo ? board.interruptMask & ~BoardRegisters.turboMaskZeroBits : board.interruptMask
            return UInt8(truncatingIfNeeded: mask >> ((3 - (address - 0x0200_7800)) * 8))
        case 0x0200_D000..<0x0200_D004:
            return board.systemControl2[Int(address - 0x0200_D000)]
        case 0x0200_C000..<0x0200_C004:
            let shift = (3 - (address - 0x0200_C000)) * 8
            return UInt8(truncatingIfNeeded: board.systemControl1 >> shift)
        case 0x0200_C800..<0x0200_C804:
            // Slot zero on non-turbo boards; a second copy of SCR1 on turbo boards
            // on the turbo boards, which moved it.
            return board.turbo ? UInt8(truncatingIfNeeded: board.systemControl1 >> ((3 - (address & 3)) * 8)) : 0
        default:
            let offset = Int((address & 0x7FFF_FFFF) - 0x020C_0000)
            // DATA_RW: heartbeat (bit 29) high and ILBC (bit 28) low with no twisted-pair
            // Ethernet connection, the other way round with one.
            return offset == 0x34 ? (board.bmap[offset] & ~0x30) | (board.ethernet.network != nil ? 0x10 : 0x20) : board.bmap[offset]
        }
    }

    static func writeByte(_ value: UInt8, at address: UInt32, board: inout BoardRegisters) throws {
        guard contains(address, board: board) else { throw MachineError.unmapped(address, write: true) }
        if let register = floppyRegister(address), var drive = board.floppy {
            defer { board.floppy = drive }
            return try drive.write(value, to: register, now: board.microseconds, interrupts: &board.interruptStatus)
        }
        if let register = floppyRegister(address) {
            if register == 8 {
                if value & 0x20 != 0 { board.resetFloppy() }
                // Eject has nothing to act on without a drive.
                return
            }
            if board.isCube030 { throw NeXTBusError(address: address, write: true) }
            if register == 5 {
                // CONFIGURE, Intel §6.2.7: three parameter bytes, no result phase. It is
                // "issued to select the special features of the 82077SL" and "need not be
                // issued if the default values … meet the system requirements".
                // Implied seek and FIFO thresholds have no transfers to affect here.
                if board.floppyPerpendicularPending {
                    // PERPENDICULAR MODE, Intel §6.2.11: one parameter byte and no result
                    // phase; "upon a reset, the 82077SL will default to the conventional
                    // mode (WGATE = 0, GAP = 0)".
                    // Recording-mode effects are unmodeled without a drive.
                    board.floppyPerpendicularPending = false
                } else if board.floppySpecifyRemaining > 0 {
                    // SPECIFY consumes two parameters with no result or IRQ.
                    // Timing and DMA-mode effects need a connected drive/transfer.
                    board.floppySpecifyRemaining -= 1
                } else if var parameters = board.floppyConfigure {
                    // Nonzero pretrack is outside this bounded command subset.
                    if parameters.count == 2 && value != 0 {
                        throw MachineError.unmapped(address, write: true)
                    }
                    parameters.append(value)
                    if parameters.count == 3 {
                        if parameters[1] & 0x10 != 0 { board.floppyPollDeadline = nil }
                        board.floppyConfigure = nil
                    } else {
                        board.floppyConfigure = parameters
                    }
                } else {
                    switch value {
                    case 0x03: board.floppySpecifyRemaining = 2
                    case 0x12: board.floppyPerpendicularPending = true
                    case 0x13: board.floppyConfigure = []
                    default: throw MachineError.unmapped(address, write: true)
                    }
                }
                board.floppyMainStatus |= 0x80
                return
            }
            if register == 7 {
                // The Configuration Control Register of Intel §2.1.8b is a register of its
                // own, so a write here does not disturb the Digital Input Register.
                // No rate-dependent transfers exist without a drive, so no latch is
                // needed yet. Unlike DSR, bit 7 does not trigger software reset.
                return
            }
            if register == 4 {
                // Intel's 82077SL datasheet §2.2.2, "DOR Reset vs DSR Reset (software
                // reset)": "the DSR Reset clears itself automatically while the DOR Reset
                // requires the host to manually clear it". So a write here restarts polling
                // on every write, without changing DOR. Reads still expose MSR.
                // Rate/precompensation have no effect without media; power-down
                // behavior is not modeled by this disconnected subset.
                if value & 0x80 != 0 {
                    board.floppyConfigure = nil
                    board.floppySpecifyRemaining = 0
                    board.floppyPerpendicularPending = false
                    board.floppyInterrupt = false
                    board.interruptStatus &= ~0x80
                    board.floppyMainStatus = (board.floppyMainStatus & ~0x40) | 0x80
                    board.floppyPollDeadline = board.microseconds + 1_000_000
                }
                return
            }
            if register == 2 {
                // §2.2.2 again: "DOR Reset has precedence over the DSR Reset … the user
                // must manually clear this reset bit in the DOR to exit the reset state",
                // so only a RESET_N edge
                // starts or cancels the single delayed poll interrupt.
                let changed = board.floppyDOR ^ value
                board.floppyDOR = value
                if changed & 4 != 0 {
                    board.floppyConfigure = nil
                    board.floppySpecifyRemaining = 0
                    board.floppyPerpendicularPending = false
                    board.floppyInterrupt = false
                    board.interruptStatus &= ~0x80
                    board.floppyPollDeadline = value & 4 != 0 ? board.microseconds + 1_000_000 : nil
                    if value & 4 != 0 { board.floppyMainStatus = (board.floppyMainStatus & ~0x40) | 0x80 }
                }
                return
            }
            throw MachineError.unmapped(address, write: true)
        }
        if (0x0200_8000..<0x0200_A000).contains(address) {
            board.dspBoard.writeHostPort(value, address: address)
            board.updateDSPInterrupt()
            return
        }
        if let register = Printer.register(address) {
            try board.printer.writeByte(value, register: register, interrupts: &board.interruptStatus)
            return
        }
        if ESP.register(address) != nil {
            try board.esp.writeByte(value, at: address, interrupts: &board.interruptStatus)
            return
        }
        if Ethernet.register(address, turbo: board.turbo) != nil {
            board.ethernet.writeByte(value, at: address, interrupts: &board.interruptStatus)
            return
        }
        if (0x0201_A000..<0x0201_C000).contains(address) {
            board.eventCounter[Int(address & 3)] = value
            if address & 3 == 0 { board.eventCounterStart = board.microseconds }
            return
        }
        if let register = Hardclock.register(address) {
            board.hardclock.writeByte(value, register: register, now: board.microseconds, interrupts: &board.interruptStatus)
            return
        }
        if let register = OpticalController.register(address) {
            // NeXTSTEP 3.3's kernel sets GPO (bit 1 of register 4) on the 68030 board with the
            // floppy controller's address at hand ($040827F6, A3 = $02014100). That board has
            // no such controller, so the select has nothing to act on.
            let value = board.isCube030 && register == 4 ? value & ~2 : value
            try board.optical.writeByte(value, register: register, interrupts: &board.interruptStatus)
            return
        }
        // ADB registers take long writes only; a byte or word write is a bus error, which
        // is what the turbo ROM's own accesses assume.
        if board.turbo && ADB.contains(address) { throw NeXTBusError(address: address, write: true) }
        if let offset = tmcRegister(address, board: board) {
            board.tmc.writeByte(value, offset: offset, interrupts: &board.interruptStatus)
            return
        }
        if let register = colorRegister(address, board: board) {
            if register < 4 {
                board.ramdac.writeByte(value, register: UInt32(register))
            } else {
                board.colorVideo[register - 4] = value
                if register == 4 && value & 1 != 0 { board.interruptStatus &= ~BoardRegisters.colorVideoInterrupt }
            }
            return
        }
        switch address {
        case 0x0200_E000..<0x0200_F000:
            try board.kms.writeByte(value, at: address, interrupts: &board.interruptStatus)
            return
        case 0x0201_8000..<0x0201_A000:
            try board.scc.writeByte(value, at: address, interrupts: &board.interruptStatus)
            return
        case 0x0201_0000..<0x0201_0004:
            board.brightness[Int(address - 0x0201_0000)] = value
            return
        case 0x0200_6010..<0x0200_6015:
            board.memoryTiming[Int(address - 0x0200_6010)] = value
            return
        case 0x0200_7000..<0x0200_7004:
            let shift = (3 - (address - 0x0200_7000)) * 8
            board.interruptStatus = (board.interruptStatus & ~(0xFF << shift)) | UInt32(value) << shift
            return
        case 0x0200_7800..<0x0200_7804:
            let shift = (3 - (address - 0x0200_7800)) * 8
            board.interruptMask = (board.interruptMask & ~(0xFF << shift)) | UInt32(value) << shift
            if board.turbo { board.interruptMask |= BoardRegisters.turboMaskZeroBits }
            return
        case 0x0200_D000..<0x0200_D004:
            let lane = Int(address - 0x0200_D000)
            // Unsupported device activation must not latch configuration.
            if lane == 0 {
                // Bits $80–$08 are the DSP's (`DSPBoard.writeControl`), $04 the remote
                // interrupt, $03 the two software interrupts.
                if value & 0x04 != 0 { throw BoardRegisters.UnsupportedControl.remoteInterrupt }
                let changed = UInt32((board.systemControl2[0] ^ value) & 3)
                board.interruptStatus = (board.interruptStatus & ~changed) | (UInt32(value) & changed)
                board.dspBoard.writeControl(value)
                board.systemControl2[0] = value
                board.updateDSPInterrupt()
                return
            }
            if lane == 1 && board.turbo {
                // Bit $80 enables the DSP's TXD interrupt.
                board.systemControl2[1] = value
                board.updateDSPInterrupt()
                return
            }
            if lane == 2 {
                var readback = value
                if value & 1 == 0 {
                    board.rtc.resetInterface()
                } else {
                    if board.systemControl2[2] & 1 == 0 { board.rtc.startInterface() }
                    if board.systemControl2[2] & 2 != 0 && value & 2 == 0 {
                        let bit = try board.rtc.exchange(value & 4 != 0)
                        readback = (value & ~4) | (bit ? 4 : 0)
                    }
                }
                board.systemControl2[2] = readback
                return
            }
            if lane == 3 {
                // Bit $80 latches the inverted non-turbo "local only" state;
                // the ROM mapping itself never changes here. Latched all the same.
                // Bits $40 and $20 are the DSP's interrupt level and memory switch
                // (`DSPBoard`).
                board.dspBoard.memoryEnable(scr2Byte3: value)
                board.systemControl2[3] = value
                board.updateDSPInterrupt()
                return
            }
            board.systemControl2[lane] = value
            return
        default: break
        }
        // Writes to identification registers do not change their readback values.
        if address >= 0x020C_0000 {
            let offset = Int((address & 0x7FFF_FFFF) - 0x020C_0000)
            if offset == 0x34 && (value ^ board.bmap[offset]) & 0x90 != 0 {
                if value & 0x90 == 0x90 { board.twistedPairSelected = true }
                if value & 0x90 == 0 { board.twistedPairSelected = false }
            }
            board.bmap[offset] = value
            if offset == 0x0C { board.updateDSPInterrupt() } // DSP HREQ/TXD interrupt enables
        }
    }
}
