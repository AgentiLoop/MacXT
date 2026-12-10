import DSP

/// Startup register subset for non-turbo boards: monochrome, or color when `color` is set.
/// Where the registers are is NetBSD's `sys/arch/next68k/include/cpu.h`, which documents
/// the hardware: the memory timings at $02006010 (`NEXT_P_MEMTIMING`), the Ethernet at
/// $02006000, the interrupt status and mask at $02007000 and $02007800, the DSP at
/// $02008000, SCR1 at $0200C000, the slot ID at $0200C800 — "NOT slot-relative", as the
/// header says — SCR2 at $0200D000, the monitor at $0200E000, the printer at $0200F000,
/// the brightness at $02010000, the optical disk at $02012000, SCSI at $02014000 with the
/// floppy at $02014100, the timer at $02016000, the SCC at $02018000 with its clock four
/// bytes on, the colour RAMDAC at $02018100 and its command register at $02018180, the
/// event counter at $0201A000 and the BMAP at $020C0000.
///
/// What those registers then do — which bit of SCR1 and SCR2 means what, how the floppy
/// controller answers, what the BMAP's Ethernet bits select — is in no document consulted.
/// That part is in no document this project holds: no NeXT or Apple manual describes the
/// SCR bits, the BMAP's Ethernet selection or the identity a cold floppy controller
/// answers with. Those are written from what the boards do — what the ROM and NeXTSTEP
/// read back, and what they go on to do with it — and each is held in place by a test and
/// by the four headless boots, which is the evidence there is for them.
/// BMAP storage is modeled here; DMA, Ethernet transport and memory timing are not.
struct BoardRegisters {
    private let model: CPUModel
    private var bmap = [UInt8](repeating: 0, count: 64)
    // Five byte latches at $02006010, which NetBSD calls `NEXT_P_MEMTIMING`. No cycle
    // timing is modelled: nothing here reads them back as timing.
    // Zero on reset is a deterministic emulator default, not a verified hardware value.
    private var memoryTiming = [UInt8](repeating: 0, count: 5)
    // Four bytes at $02010000, `NEXT_P_BRIGHTNESS` in NetBSD's cpu.h. Stored and read
    // back; no display side effects, since the host window has its own brightness.
    // Zero on reset is an emulator default; physical brightness semantics are unverified.
    private var brightness = [UInt8](repeating: 0, count: 4)
    private var optical = OpticalController()
    private var hardclock = Hardclock()
    // Device time in microseconds, advanced by the bus.
    private var microseconds: UInt64 = 0
    // Event counter at $0201A000 — `NEXT_P_EVENTC` — repeating every 4 bytes through
    // $0201BFFF, the repeat being the board's own decode: reading byte 0 latches the 20-bit
    // microsecond count into all four bytes, writing byte 0 restarts the count, and
    // bytes 1–3 read back the latch or what was written to them.
    private var eventCounter = [UInt8](repeating: 0, count: 4)
    private var eventCounterStart: UInt64 = 0
    private var systemControl2 = [UInt8](repeating: 0, count: 4)
    // All current diagnostic profiles use the old RTC; newer RTC chips are absent.
    private var rtc = RTCSerial()
    private var kms = KMS()
    private var scc = SCC()
    private var dma = DMAController()
    private var esp: ESP
    private var ethernet = Ethernet()
    private var printer = Printer()
    private var videoRetraceDue: UInt64 = 1000
    // Color boards only. NetBSD names these: `NEXT_P_C16_DAC_0` through `_3` at $02018100,
    // the command register `NEXT_P_C16_CMD_REG` at $02018180, and the Warp 9C memory
    // controller's `NEXT_P_DRAM_TIMING` and `NEXT_P_VRAM_TIMING` at $02018190 and $02018198.
    // What the registers do: Brooktree's part answers for the RAMDAC itself in
    // `Bt463.swift`, and the board's decode is the RAMDAC
    // and three bytes at $02018180, $02018190 and $02018198, decode mask $1E1FF. The
    // first is the color video command (bit 0 clears the retrace interrupt, bit 1 arms
    // it for one retrace, bit 2 unblanks); the other two are memory timing storage.
    private let color: Bool
    private let turbo: Bool
    private var tmc: TMC
    private var adb = ADB()
    private var ramdac = Bt463()
    private var colorVideo = [UInt8](repeating: 0, count: 3)
    static let colorVideoInterrupt: UInt32 = 0x0000_2000
    // BMAP data register ($020C0034) bits 31 and 28 both set select the twisted-pair
    // transceiver, both clear thin wire — what NeXTSTEP's driver writes and reads back
    // here. No twisted-pair
    // network is attached, so that selection disconnects Ethernet loopback.
    private var twistedPairSelected = false
    // Floppy control/status at $02014108 and the Intel 82077 at $02014100–$02014107,
    // The floppy is at $02014100 in NetBSD's cpu.h, a hundred bytes above SCSI; the
    // decode mask $1E12F is the board's, not the controller's. With a drive connected the
    // registers are `floppy`'s. Without one
    // the controller answers the startup probe only, from the fields below: bit $40 of a
    // control write selects the 82077 instead of SCSI for DMA on non-68030 boards, and
    // as no DMA transfer runs then, the selection is not stored.
    private var floppy: Floppy?
    private var floppyMainStatus: UInt8 = 0
    private var floppyDOR: UInt8 = 0
    private var floppyInterrupt = false
    private var floppyPollDeadline: UInt64?
    private var floppyConfigure: [UInt8]?
    private var floppySpecifyRemaining = 0
    private var floppyPerpendicularPending = false
    private var interruptStatus: UInt32 = 0
    /// The DSP and the board's side of it (`DSPBoard`).
    private var dspBoard: DSPBoard
    /// Not hardware: see `ATCFrameCounts`.
    var atcFrameCounts: ATCFrameCounts {
        get { dspBoard.atcFrameCounts }
        set { dspBoard.atcFrameCounts = newValue }
    }
    private var interruptMask: UInt32 = 0

    enum UnsupportedControl: Error, CustomStringConvertible {
        case remoteInterrupt, opticalFloppySelect

        var description: String {
            if case .opticalFloppySelect = self { return "Unimplemented optical control: floppy select" }
            return "Unimplemented SCR2 control: \(selfName)"
        }
        private var selfName: String {
            switch self {
            case .remoteInterrupt: "remote interrupt"
            case .opticalFloppySelect: "optical/floppy select"
            }
        }
    }

    /// The NextBus slots' interrupt request (NetBSD's NEXT_I_REMOTE, level 5), as a board's NBIC
    /// drives it: a board raises it, and the CPU sees level 5 until the board clears it.
    var remoteInterrupt: Bool {
        get { interruptStatus & 0x0001_0000 != 0 }
        set { if newValue { interruptStatus |= 0x0001_0000 } else { interruptStatus &= ~0x0001_0000 } }
    }

    // The interrupt layout is NetBSD's next68k/include/cpu.h, which names every bit.
    var interruptLevel: Int {
        let pending = interruptStatus & interruptMask
        if pending & 0xC000_0000 != 0 { return 7 }
        if pending & 0x2000_0000 != 0 && systemControl2[2] & 0x80 != 0 { return 7 }
        if pending & 0x3FFC_0000 != 0 { return 6 }
        if pending & 0x0003_8000 != 0 { return 5 }
        if pending & 0x0000_4000 != 0 { return 4 }
        if pending & 0x0000_3FFC != 0 { return 3 }
        if pending & 2 != 0 { return 2 }
        return pending & 1 != 0 ? 1 : 0
    }

    /// `turbo` selects a turbo board: a cube, or a station when `color` is set.
    /// `floppyDrive` connects a floppy disk drive, which the 68040 boards can have.
    init(model: CPUModel, color: Bool = false, turbo: Bool = false, screen: ScreenSize = .standard,
         rom: [UInt8]? = nil, scsiTargets: [Int: SCSITarget] = [:], floppyDrive: Bool = false) {
        self.model = model
        dspBoard = DSPBoard(model: model, turbo: turbo)
        if floppyDrive && model == .m68040 { floppy = Floppy() }
        self.color = color
        self.turbo = turbo
        dma.turbo = turbo
        ethernet.turbo = turbo
        kms.revision = turbo ? 1 : 0
        var ignored: UInt32 = 0
        ethernet.reset(interrupts: &ignored)
        tmc = TMC(station: color, color: color)
        tmc.screen = screen
        rtc = RTCSerial(rom: rom, color: color, turbo: turbo)
        esp = ESP(is53C90A: model == .m68040, targets: scsiTargets)
        systemControl2 = systemControl2Reset
        dspBoard.memoryEnable(scr2Byte3: systemControl2[3])
    }

    // Turbo boards reset SCR2 with the 25 MHz video mode and local-only bits set: the
    // state their ROM expects to find before it writes the register itself.
    private var systemControl2Reset: [UInt8] { turbo ? [0, 0, 0x10, 0x80] : [0, 0, 0, 0] }
    // Interrupt mask bits a turbo board always enables and reads back as zero
    // No manual consulted describes them; the ROM's own reads are the evidence.
    private static let turboMaskZeroBits: UInt32 = 0xC22E_7600

    private var systemControl1: UInt32 {
        // Turbo boards report system type 4 here, with the slot bits set on a station;
        // the rest of their identity is in the TMC's register.
        if turbo { return color ? 0xF000_4000 : 0x0000_4000 }
        // Slot 0, DMA revision 1, 25 MHz CPU, 100 ns memory/video.
        // Experimental 68000/68020 selections use the 68030 board identity.
        // The slot ID at $0200C800 (`NEXT_P_SID`, and NetBSD notes it is not slot-relative)
        // carries the system type: 2 is the cube, 3 the colour station. The address is
        // NetBSD's; the values are what each ROM reads back and accepts as its own.
        return model == .m68040 ? (color ? 0x0001_3052 : 0x0001_2052) : 0x0001_0152
    }

    private func tmcRegister(_ address: UInt32) -> UInt32? { turbo ? TMC.register(address) : nil }

    /// 0–3 for the RAMDAC and 4–6 for the color video bytes; nil elsewhere or on monochrome.
    /// A turbo board has only the RAMDAC, every four bytes from $0201C000 through $0201DFFF
    /// — the turbo boards moved it there from the $02018100 of the other colour boards.
    private func colorRegister(_ address: UInt32) -> Int? {
        guard color else { return nil }
        if turbo { return (0x0201_C000..<0x0201_E000).contains(address) ? Int(address & 3) : nil }
        guard (0x0201_8000..<0x0201_A000).contains(address) else { return nil }
        switch (address - 0x0200_0000) & 0x1_E1FF {
        case 0x1_8100...0x1_8103: return Int(address & 3)
        case 0x1_8180: return 4
        case 0x1_8190: return 5
        case 0x1_8198: return 6
        default: return nil
        }
    }

    func contains(_ address: UInt32) -> Bool {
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
            || colorRegister(address) != nil
            || tmcRegister(address) != nil
            || (turbo && ADB.contains(address))
            || Self.floppyRegister(address) != nil
            || ESP.register(address) != nil
            || Ethernet.register(address, turbo: turbo) != nil
            || Hardclock.register(address) != nil
            || (0x0201_A000..<0x0201_C000).contains(address)
            || (model == .m68040 && !turbo && ((0x020C_0000..<0x020C_0040).contains(address)
                || (0x820C_0000..<0x820C_0040).contains(address)))
    }

    /// Offset 0–8 within the floppy block for addresses that decode to it.
    private static func floppyRegister(_ address: UInt32) -> UInt32? {
        guard (0x0201_4000..<0x0201_6000).contains(address) else { return nil }
        let decoded = (address - 0x0200_0000) & 0x1_E12F
        return (0x1_4100...0x1_4108).contains(decoded) ? decoded - 0x1_4100 : nil
    }

    /// The 68030 board is the original cube; the others are its 68040 successors.
    private var isCube030: Bool { model != .m68040 }

    mutating func readByte(at address: UInt32) throws -> UInt8 {
        guard contains(address) else { throw MachineError.unmapped(address, write: false) }
        if let register = Self.floppyRegister(address), var floppy {
            defer { self.floppy = floppy }
            // Reserved-register identity: see the same registers without a drive below.
            switch register {
            case 3: return turbo ? (color ? 0x03 : 0) : 0x03
            case 6: return turbo ? (color ? 0xC0 : 0xF0) : 0x41
            default: return floppy.read(register, interrupts: &interruptStatus)
            }
        }
        if let register = Self.floppyRegister(address) {
            // floppy_stat_read: no media ID; the drive-ID bit reports "no drive" except
            // on the 68030 Computer, where the absent 82077 bus-errors instead.
            if register == 8 { return isCube030 ? 0 : 0x04 }
            if isCube030 { throw NeXTBusError(address: address, write: false) }
            // A cold, disconnected controller, as the ROM probes it before any drive is
            // selected. Intel's datasheet gives the register set (§2.1); what a NeXT board
            // answers with nothing attached is the board's own, and `FloppyConfigureTests`
            // and the four boots are what hold these values in place.
            // Only disconnected CONFIGURE, SPECIFY and PERPENDICULAR are supported.
            switch register {
            case 0: return floppyInterrupt ? 0x82 : 0x02
            case 1: return 0xC0 // status B fixed high bits
            case 2: return floppyDOR & 0x0F // no connected motors
            case 7: return 0 // digital input
            // Reserved-register identity, which the ROM uses to tell the boards apart: turbo boards answer
            // by machine, the station with 3 (color) and $C0, the cube with 0 and $F0.
            case 3: return turbo ? (color ? 0x03 : 0) : 0x03
            case 4: return floppyMainStatus
            case 5:
                // Empty FIFO reads return zero and leave the controller ready.
                floppyMainStatus = 0x80
                floppyInterrupt = false
                interruptStatus &= ~0x80
                return 0
            case 6: return turbo ? (color ? 0xC0 : 0xF0) : 0x41
            default: throw MachineError.unmapped(address, write: false)
            }
        }
        if (0x0200_8000..<0x0200_A000).contains(address) {
            // DSP host port, eight bytes repeating (NetBSD cpu.h NEXT_P_DSP; decode
            // mask $1E007).
            let value = dspBoard.readHostPort(address)
            updateDSPInterrupt()
            return value
        }
        if let register = Printer.register(address) {
            return printer.readByte(register, interrupts: &interruptStatus)
        }
        if ESP.register(address) != nil {
            return try esp.readByte(at: address, interrupts: &interruptStatus)
        }
        if Ethernet.register(address, turbo: turbo) != nil { return try ethernet.readByte(at: address, savedNibble: dma.ethernetSavedNibble) }
        if (0x0201_A000..<0x0201_C000).contains(address) {
            let lane = Int(address & 3)
            if lane == 0 {
                let count = UInt32(truncatingIfNeeded: microseconds - eventCounterStart) & 0xF_FFFF
                for byte in eventCounter.indices { eventCounter[byte] = UInt8(truncatingIfNeeded: count >> (24 - 8 * byte)) }
            }
            return eventCounter[lane]
        }
        if let register = Hardclock.register(address) {
            return hardclock.readByte(register, now: microseconds, interrupts: &interruptStatus)
        }
        if let register = OpticalController.register(address) { return optical.readByte(register) }
        if turbo && ADB.contains(address) {
            guard let value = adb.readLong(address & 0xFC) else { throw NeXTBusError(address: address, write: false) }
            return UInt8(truncatingIfNeeded: value >> ((3 - (address & 3)) * 8))
        }
        if let offset = tmcRegister(address) { return tmc.readByte(offset) }
        if let register = colorRegister(address) {
            return register < 4 ? ramdac.readByte(UInt32(register)) : colorVideo[register - 4]
        }
        switch address {
        case 0x0200_E000..<0x0200_F000:
            return kms.readByte(at: address, interrupts: &interruptStatus)
        case 0x0201_8000..<0x0201_A000:
            return scc.readByte(at: address, interrupts: &interruptStatus)
        case 0x0201_0000..<0x0201_0004:
            return brightness[Int(address - 0x0201_0000)]
        case 0x0200_6010..<0x0200_6015:
            return memoryTiming[Int(address - 0x0200_6010)]
        case 0x0200_7000..<0x0200_7004:
            return UInt8(truncatingIfNeeded: interruptStatus >> ((3 - (address - 0x0200_7000)) * 8))
        case 0x0200_7800..<0x0200_7804:
            let mask = turbo ? interruptMask & ~Self.turboMaskZeroBits : interruptMask
            return UInt8(truncatingIfNeeded: mask >> ((3 - (address - 0x0200_7800)) * 8))
        case 0x0200_D000..<0x0200_D004:
            return systemControl2[Int(address - 0x0200_D000)]
        case 0x0200_C000..<0x0200_C004:
            let shift = (3 - (address - 0x0200_C000)) * 8
            return UInt8(truncatingIfNeeded: systemControl1 >> shift)
        case 0x0200_C800..<0x0200_C804:
            // Slot zero on non-turbo boards; a second copy of SCR1 on turbo boards
            // on the turbo boards, which moved it.
            return turbo ? UInt8(truncatingIfNeeded: systemControl1 >> ((3 - (address & 3)) * 8)) : 0
        default:
            let offset = Int((address & 0x7FFF_FFFF) - 0x020C_0000)
            // DATA_RW: heartbeat (bit 29) high and ILBC (bit 28) low with no twisted-pair
            // Ethernet connection, the other way round with one.
            return offset == 0x34 ? (bmap[offset] & ~0x30) | (ethernet.network != nil ? 0x10 : 0x20) : bmap[offset]
        }
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32) throws {
        guard contains(address) else { throw MachineError.unmapped(address, write: true) }
        if let register = Self.floppyRegister(address), var floppy {
            defer { self.floppy = floppy }
            return try floppy.write(value, to: register, now: microseconds, interrupts: &interruptStatus)
        }
        if let register = Self.floppyRegister(address) {
            if register == 8 {
                if value & 0x20 != 0 { resetFloppy() }
                // Eject has nothing to act on without a drive.
                return
            }
            if isCube030 { throw NeXTBusError(address: address, write: true) }
            if register == 5 {
                // CONFIGURE, Intel §6.2.7: three parameter bytes, no result phase. It is
                // "issued to select the special features of the 82077SL" and "need not be
                // issued if the default values … meet the system requirements".
                // Implied seek and FIFO thresholds have no transfers to affect here.
                if floppyPerpendicularPending {
                    // PERPENDICULAR MODE, Intel §6.2.11: one parameter byte and no result
                    // phase; "upon a reset, the 82077SL will default to the conventional
                    // mode (WGATE = 0, GAP = 0)".
                    // Recording-mode effects are unmodeled without a drive.
                    floppyPerpendicularPending = false
                } else if floppySpecifyRemaining > 0 {
                    // SPECIFY consumes two parameters with no result or IRQ.
                    // Timing and DMA-mode effects need a connected drive/transfer.
                    floppySpecifyRemaining -= 1
                } else if var parameters = floppyConfigure {
                    // Nonzero pretrack is outside this bounded command subset.
                    if parameters.count == 2 && value != 0 {
                        throw MachineError.unmapped(address, write: true)
                    }
                    parameters.append(value)
                    if parameters.count == 3 {
                        if parameters[1] & 0x10 != 0 { floppyPollDeadline = nil }
                        floppyConfigure = nil
                    } else {
                        floppyConfigure = parameters
                    }
                } else {
                    switch value {
                    case 0x03: floppySpecifyRemaining = 2
                    case 0x12: floppyPerpendicularPending = true
                    case 0x13: floppyConfigure = []
                    default: throw MachineError.unmapped(address, write: true)
                    }
                }
                floppyMainStatus |= 0x80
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
                    floppyConfigure = nil
                    floppySpecifyRemaining = 0
                    floppyPerpendicularPending = false
                    floppyInterrupt = false
                    interruptStatus &= ~0x80
                    floppyMainStatus = (floppyMainStatus & ~0x40) | 0x80
                    floppyPollDeadline = microseconds + 1_000_000
                }
                return
            }
            if register == 2 {
                // §2.2.2 again: "DOR Reset has precedence over the DSR Reset … the user
                // must manually clear this reset bit in the DOR to exit the reset state",
                // so only a RESET_N edge
                // starts or cancels the single delayed poll interrupt.
                let changed = floppyDOR ^ value
                floppyDOR = value
                if changed & 4 != 0 {
                    floppyConfigure = nil
                    floppySpecifyRemaining = 0
                    floppyPerpendicularPending = false
                    floppyInterrupt = false
                    interruptStatus &= ~0x80
                    floppyPollDeadline = value & 4 != 0 ? microseconds + 1_000_000 : nil
                    if value & 4 != 0 { floppyMainStatus = (floppyMainStatus & ~0x40) | 0x80 }
                }
                return
            }
            throw MachineError.unmapped(address, write: true)
        }
        if (0x0200_8000..<0x0200_A000).contains(address) {
            dspBoard.writeHostPort(value, address: address)
            updateDSPInterrupt()
            return
        }
        if let register = Printer.register(address) {
            try printer.writeByte(value, register: register, interrupts: &interruptStatus)
            return
        }
        if ESP.register(address) != nil {
            try esp.writeByte(value, at: address, interrupts: &interruptStatus)
            return
        }
        if Ethernet.register(address, turbo: turbo) != nil {
            ethernet.writeByte(value, at: address, interrupts: &interruptStatus)
            return
        }
        if (0x0201_A000..<0x0201_C000).contains(address) {
            eventCounter[Int(address & 3)] = value
            if address & 3 == 0 { eventCounterStart = microseconds }
            return
        }
        if let register = Hardclock.register(address) {
            hardclock.writeByte(value, register: register, now: microseconds, interrupts: &interruptStatus)
            return
        }
        if let register = OpticalController.register(address) {
            // NeXTSTEP 3.3's kernel sets GPO (bit 1 of register 4) on the 68030 board with the
            // floppy controller's address at hand ($040827F6, A3 = $02014100). That board has
            // no such controller, so the select has nothing to act on.
            let value = isCube030 && register == 4 ? value & ~2 : value
            try optical.writeByte(value, register: register, interrupts: &interruptStatus)
            return
        }
        // ADB registers take long writes only; a byte or word write is a bus error, which
        // is what the turbo ROM's own accesses assume.
        if turbo && ADB.contains(address) { throw NeXTBusError(address: address, write: true) }
        if let offset = tmcRegister(address) {
            tmc.writeByte(value, offset: offset, interrupts: &interruptStatus)
            return
        }
        if let register = colorRegister(address) {
            if register < 4 {
                ramdac.writeByte(value, register: UInt32(register))
            } else {
                colorVideo[register - 4] = value
                if register == 4 && value & 1 != 0 { interruptStatus &= ~Self.colorVideoInterrupt }
            }
            return
        }
        switch address {
        case 0x0200_E000..<0x0200_F000:
            try kms.writeByte(value, at: address, interrupts: &interruptStatus)
            return
        case 0x0201_8000..<0x0201_A000:
            try scc.writeByte(value, at: address, interrupts: &interruptStatus)
            return
        case 0x0201_0000..<0x0201_0004:
            brightness[Int(address - 0x0201_0000)] = value
            return
        case 0x0200_6010..<0x0200_6015:
            memoryTiming[Int(address - 0x0200_6010)] = value
            return
        case 0x0200_7000..<0x0200_7004:
            let shift = (3 - (address - 0x0200_7000)) * 8
            interruptStatus = (interruptStatus & ~(0xFF << shift)) | UInt32(value) << shift
            return
        case 0x0200_7800..<0x0200_7804:
            let shift = (3 - (address - 0x0200_7800)) * 8
            interruptMask = (interruptMask & ~(0xFF << shift)) | UInt32(value) << shift
            if turbo { interruptMask |= Self.turboMaskZeroBits }
            return
        case 0x0200_D000..<0x0200_D004:
            let lane = Int(address - 0x0200_D000)
            // Unsupported device activation must not latch configuration.
            if lane == 0 {
                // Bits $80–$08 are the DSP's (`DSPBoard.writeControl`), $04 the remote
                // interrupt, $03 the two software interrupts.
                if value & 0x04 != 0 { throw UnsupportedControl.remoteInterrupt }
                let changed = UInt32((systemControl2[0] ^ value) & 3)
                interruptStatus = (interruptStatus & ~changed) | (UInt32(value) & changed)
                dspBoard.writeControl(value)
                systemControl2[0] = value
                updateDSPInterrupt()
                return
            }
            if lane == 1 && turbo {
                // Bit $80 enables the DSP's TXD interrupt.
                systemControl2[1] = value
                updateDSPInterrupt()
                return
            }
            if lane == 2 {
                var readback = value
                if value & 1 == 0 {
                    rtc.resetInterface()
                } else {
                    if systemControl2[2] & 1 == 0 { rtc.startInterface() }
                    if systemControl2[2] & 2 != 0 && value & 2 == 0 {
                        let bit = try rtc.exchange(value & 4 != 0)
                        readback = (value & ~4) | (bit ? 4 : 0)
                    }
                }
                systemControl2[2] = readback
                return
            }
            if lane == 3 {
                // Bit $80 latches the inverted non-turbo "local only" state;
                // the ROM mapping itself never changes here. Latched all the same.
                // Bits $40 and $20 are the DSP's interrupt level and memory switch
                // (`DSPBoard`).
                dspBoard.memoryEnable(scr2Byte3: value)
                systemControl2[3] = value
                updateDSPInterrupt()
                return
            }
            systemControl2[lane] = value
            return
        default: break
        }
        // Writes to identification registers do not change their readback values.
        if address >= 0x020C_0000 {
            let offset = Int((address & 0x7FFF_FFFF) - 0x020C_0000)
            if offset == 0x34 && (value ^ bmap[offset]) & 0x90 != 0 {
                if value & 0x90 == 0x90 { twistedPairSelected = true }
                if value & 0x90 == 0 { twistedPairSelected = false }
            }
            bmap[offset] = value
            if offset == 0x0C { updateDSPInterrupt() } // DSP HREQ/TXD interrupt enables
        }
    }

    /// The DSP's interrupts to the CPU in the interrupt status register: NetBSD cpu.h
    /// NEXT_I_DSP_3 (bit 6, level 3) and NEXT_I_DSP_4 (bit 14, level 4).
    private mutating func updateDSPInterrupt() {
        let (level3, level4) = dspBoard.cpuInterrupts(scr2: systemControl2, bmapEnables: bmap[0x0C])
        interruptStatus &= ~(Self.dspLevel3 | Self.dspLevel4)
        if level3 { interruptStatus |= Self.dspLevel3 }
        if level4 { interruptStatus |= Self.dspLevel4 }
    }
    private static let dspLevel3: UInt32 = 0x0000_0040, dspLevel4: UInt32 = 0x0000_4000

    /// True while the DSP runs or its DMA has work: device time must step it every microsecond.
    var dspActive: Bool { dspBoard.isActive(dmaReady: dma.dspReady) }

    /// One microsecond of the DSP and its DMA channel (`DSPBoard.microsecond`).
    mutating func dspMicrosecond(ram: inout [UInt8]) {
        dspBoard.microsecond(dma: &dma, ram: &ram, interrupts: &interruptStatus)
        updateDSPInterrupt()
    }

    /// Aligned long write to an ADB register; false when `address` is not one.
    mutating func writeADBLong(_ value: UInt32, at address: UInt32) throws -> Bool {
        guard turbo, ADB.contains(address), address & 3 == 0 else { return false }
        guard adb.writeLong(value, register: address & 0xFF, interrupts: &interruptStatus) else {
            throw NeXTBusError(address: address, write: true)
        }
        return true
    }

    /// Aligned long write to the KMS data register ($0200E004, aliased every 16 bytes).
    mutating func writeKMSData(_ value: UInt32) throws {
        try kms.writeData(value, interrupts: &interruptStatus)
    }

    /// A host key press or release; see `KMS.key`.
    mutating func key(_ keycode: UInt8, modifiers: UInt8, down: Bool) throws {
        try kms.key(keycode, modifiers: modifiers, down: down, interrupts: &interruptStatus)
    }

    /// Host mouse movement and button state; see `KMS.mouse`.
    mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool) {
        kms.mouse(dx: dx, dy: dy, left: left, right: right, interrupts: &interruptStatus)
    }

    var keyboardMouseRecordPending: Bool { kms.recordPending }

    /// Aligned long write to the printer data register ($0200F004, aliased every 16 bytes).
    mutating func writePrinterData(_ value: UInt32) throws {
        try printer.writeData(value, interrupts: &interruptStatus)
    }

    /// 32-bit DMA controller register access; `address` is a device-bank address.
    func readDMALong(at address: UInt32) -> UInt32? {
        if turbo, (0x0200_0000..<0x0202_0000).contains(address), (address - 0x0200_0000) & 0x1_EFFF == 0x4050 {
            return dma.ethernetSavedLimit
        }
        return DMAController.register(at: address).map { dma.readLong(channel: $0.channel, register: $0.register) }
    }

    mutating func writeDMALong(_ value: UInt32, at address: UInt32) throws -> Bool {
        guard let target = DMAController.register(at: address) else { return false }
        try dma.writeLong(value, channel: target.channel, register: target.register, interrupts: &interruptStatus)
        return true
    }

    // The 68030 ROM (Rev 1.0 v43) reads and writes the first byte of a channel's CSR alone:
    // MOVE.B #$10,(A1) at $8BDC resets the SCSI channel, MOVE.B #1,(A0) at $29EA enables
    // the SCC's and BTST #0,(A0) at $2A16 tests that it is. So the byte read is the status
    // and the byte written holds the commands a long write has in its second byte.
    func readDMAByte(at address: UInt32) -> UInt8? {
        guard isCube030, let target = DMAController.register(at: address), case .csr = target.register else { return nil }
        return UInt8(dma.readLong(channel: target.channel, register: .csr) >> 24)
    }

    mutating func writeDMAByte(_ value: UInt8, at address: UInt32) throws -> Bool {
        guard isCube030, let target = DMAController.register(at: address), case .csr = target.register else { return false }
        try dma.writeLong(UInt32(value) << 16, channel: target.channel, register: .csr, interrupts: &interruptStatus)
        return true
    }

    /// One Ethernet I/O pass; microseconds until the next, or nil while held in reset.
    /// One optical ECC step when one is pending; false when none is.
    mutating func opticalECCStep(ram: inout [UInt8]) throws -> Bool {
        guard optical.eccPending else { return false }
        try optical.eccStep(dma: &dma, ram: &ram, interrupts: &interruptStatus)
        return true
    }

    /// One SCSI DMA burst per instruction: bounded scheduling, not cycle accuracy.
    mutating func scsiIO(ram: inout [UInt8]) throws {
        if esp.takeDMAFlush() { try dma.scsiFlush(ram: &ram, interrupts: &interruptStatus) }
        var filled = false
        if esp.dmaWrites {
            if esp.dmaWritePrologue() {
                filled = try dma.scsiSend(accept: { esp.dmaAccept($0) }, ram: ram, interrupts: &interruptStatus)
            }
        } else {
            filled = try dma.scsiReceive(nextByte: { esp.dmaByte() }, ram: &ram, interrupts: &interruptStatus)
        }
        esp.dmaServiceComplete(filledBurst: filled, interrupts: &interruptStatus)
    }

    /// The device at a SCSI ID; see `ESP[target:]`.
    subscript(scsiTarget id: Int) -> SCSITarget? {
        get { esp[target: id] }
        set { esp[target: id] = newValue }
    }

    /// Whether the floppy drive holds a disk; nil without a drive.
    var floppyHasMedia: Bool? { floppy?.hasMedia }

    /// Puts a disk in the floppy drive, or with nil takes it out.
    mutating func insertFloppy(_ media: Media?) throws {
        if let media { try floppy?.insert(media) } else { floppy?.eject() }
    }

    /// True when the floppy controller's next step is due.
    var floppyEventDue: Bool {
        guard let deadline = floppy?.deadline else { return false }
        return microseconds >= deadline
    }

    /// That step: a sector to or from memory through the DMA channel, or an interrupt.
    mutating func floppyEvent(ram: inout [UInt8]) throws {
        try floppy?.event(now: microseconds, dma: &dma, ram: &ram, interrupts: &interruptStatus)
    }

    /// The clock chip's time in seconds since 1970, which starts as the host's. Set
    /// before the machine runs, it makes a run repeatable.
    var clockSeconds: Int {
        get { rtc.seconds }
        set { rtc.seconds = newValue }
    }

    var soundOutputActive: Bool { kms.soundOutActive }

    /// Receives the sound the guest plays.
    var soundSink: SoundBuffer? {
        get { kms.sink }
        set { kms.sink = newValue }
    }

    /// The SCC's channel A asks for bytes to transmit and the DMA controller has some.
    var sccDMAActive: Bool { scc.transmitRequest && dma.sccTransmitReady }

    /// One microsecond of that: one byte from memory to the transmitter.
    mutating func sccMicrosecond(ram: [UInt8]) {
        if let byte = dma.sccTransmitByte(ram: ram, interrupts: &interruptStatus) {
            scc.transmitRequested(byte, interrupts: &interruptStatus)
        }
    }

    /// The sound output loop's share of one microsecond; it reads DMA memory.
    mutating func soundMicrosecond(ram: [UInt8]) {
        kms.soundOutMicrosecond(dma: &dma, ram: ram, interrupts: &interruptStatus)
    }

    /// True while `scsiIO` has nothing to do.
    var scsiQuiet: Bool { esp.dmaIdle && dma.scsiIdle }

    var opticalECCPending: Bool { optical.eccPending }

    /// Which of the coming `advanceMicrosecond` calls is the first to do more than count
    /// (1 is the next one): the vertical retrace, a timer or timeout running out, the
    /// clock's next second, or the sound output's next request.
    var quietMicroseconds: Int {
        var next = min(videoRetraceDue, microseconds + (1_000_000 - microseconds % 1_000_000))
        if kms.soundOutActive { next = min(next, microseconds + UInt64(kms.soundOutQuietMicroseconds)) }
        if dspActive { next = microseconds + 1 }
        if sccDMAActive { next = microseconds + 1 }
        if let deadline = floppyPollDeadline { next = min(next, deadline) }
        if let deadline = floppy?.deadline { next = min(next, deadline) }
        if let deadline = hardclock.deadline { next = min(next, deadline) }
        if esp.selectionRemaining > 0 { next = min(next, microseconds + UInt64(esp.selectionRemaining)) }
        return next > microseconds ? Int(next - microseconds) : 1
    }

    /// `count` microseconds of device time, fewer than `quietMicroseconds`.
    mutating func pass(quietMicroseconds count: Int) {
        microseconds += UInt64(count)
        esp.pass(quietMicroseconds: count)
        kms.passSoundOut(quietMicroseconds: count)
    }

    /// One microsecond of device time.
    mutating func advanceMicrosecond() {
        microseconds += 1
        if microseconds % 1_000_000 == 0 { rtc.advanceSecond() }
        // Vertical retrace at 68 Hz, first 1 ms after reset: the rate NeXTSTEP's video
        // driver counts on, and the rate the four boots reproduce.
        if microseconds >= videoRetraceDue {
            videoRetraceDue += 1_000_000 / 68
            if turbo {
                tmc.videoRetrace(interrupts: &interruptStatus)
            } else if !color {
                dma.videoRetrace(interrupts: &interruptStatus)
            } else if colorVideo[0] & 2 != 0 {
                // One interrupt per arming.
                interruptStatus |= Self.colorVideoInterrupt
                colorVideo[0] &= ~2
            }
        }
        if let deadline = floppyPollDeadline, microseconds >= deadline {
            floppyPollDeadline = nil
            floppyMainStatus = (floppyMainStatus & ~0x0F) | 0x80
            floppyInterrupt = true
            interruptStatus |= 0x80
        }
        esp.advanceMicrosecond(interrupts: &interruptStatus)
        hardclock.advance(now: microseconds, interrupts: &interruptStatus)
    }

    /// The network on the Ethernet connector, if any; see `Ethernet.network`.
    var network: (any NetworkAttachment)? {
        get { ethernet.network }
        set { ethernet.network = newValue }
    }

    /// The Ethernet link's speed; see `Ethernet.megabitsPerSecond`.
    var networkSpeed: Int {
        get { ethernet.megabitsPerSecond }
        set { ethernet.megabitsPerSecond = newValue }
    }

    /// Above 10 Mb, once after the guest has written an Ethernet mode register or the
    /// control register of one of its DMA channels: microseconds until the pass that is
    /// to follow.
    mutating func ethernetPassWanted() -> Int? {
        guard dma.ethernetStarted || ethernet.modeWritten else { return nil }
        dma.ethernetStarted = false
        ethernet.modeWritten = false
        return ethernet.megabitsPerSecond > 10 ? ethernet.pace : nil
    }

    mutating func ethernetIO(ram: inout [UInt8]) throws -> Int? {
        // Only the BMAP boards have a twisted-pair transceiver to select.
        let link = ethernet.link(twistedPair: twistedPairSelected, thinWireOnly: model != .m68040)
        return try ethernet.io(link: link, now: microseconds, dma: &dma, ram: &ram, interrupts: &interruptStatus)
    }

    private mutating func resetFloppy() {
        floppy?.reset(interrupts: &interruptStatus)
        // Intel §2.2.1: "the RESET pin is a global reset and clears all registers except
        // those programmed by the SPECIFY command. The DOR Reset bit is enabled and must be
        // cleared by the host to exit the reset state." Both resets "reset the 8272 core
        // which affects drive status information" (§2.2.2), which is why MSR survives here
        // while the DOR goes and polling is cancelled.
        floppyDOR = 0
        floppyConfigure = nil
        floppySpecifyRemaining = 0
        floppyPerpendicularPending = false
        floppyPollDeadline = nil
        floppyInterrupt = false
        interruptStatus &= ~0x80
    }

    mutating func reset() {
        resetFloppy()
        bmap = [UInt8](repeating: 0, count: 64)
        memoryTiming = [UInt8](repeating: 0, count: 5)
        brightness = [UInt8](repeating: 0, count: 4)
        optical.reset(interrupts: &interruptStatus)
        hardclock.reset()
        systemControl2 = systemControl2Reset
        rtc.reset() // Battery-backed RAM survives a board reset.
        kms.reset()
        dma.reset()
        interruptStatus = 0
        scc.reset(interrupts: &interruptStatus)
        esp.reset(interrupts: &interruptStatus)
        printer.reset(interrupts: &interruptStatus)
        videoRetraceDue = microseconds + 1000
        colorVideo[0] = 0
        tmc.reset()
        adb = ADB()
        ethernet.reset(interrupts: &interruptStatus)
        twistedPairSelected = false
        interruptMask = 0
        dspBoard.reset(scr2Byte3: systemControl2[3])
    }
}
