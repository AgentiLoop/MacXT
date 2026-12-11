import Bt463RAMDAC
import NeXTTurboMemoryController
import NeXTPrinterInterface
import NeXTADB
import NeXTHardclock
import EmulatorAudio
import EmulatorMedia
import Intel82077
import MB8795Ethernet
import MC68HC68T1
import NCR53C90
import NeXTKMS
import NeXTdimension
import SCSITargetKit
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
    let model: CPUModel
    var bmap = [UInt8](repeating: 0, count: 64)
    // Five byte latches at $02006010, which NetBSD calls `NEXT_P_MEMTIMING`. No cycle
    // timing is modelled: nothing here reads them back as timing.
    // Zero on reset is a deterministic emulator default, not a verified hardware value.
    var memoryTiming = [UInt8](repeating: 0, count: 5)
    // Four bytes at $02010000, `NEXT_P_BRIGHTNESS` in NetBSD's cpu.h. Stored and read
    // back; no display side effects, since the host window has its own brightness.
    // Zero on reset is an emulator default; physical brightness semantics are unverified.
    var brightness = [UInt8](repeating: 0, count: 4)
    var optical = OpticalController()
    var hardclock = Hardclock()
    // Device time in microseconds, advanced by the bus.
    var microseconds: UInt64 = 0
    // Event counter at $0201A000 — `NEXT_P_EVENTC` — repeating every 4 bytes through
    // $0201BFFF, the repeat being the board's own decode: reading byte 0 latches the 20-bit
    // microsecond count into all four bytes, writing byte 0 restarts the count, and
    // bytes 1–3 read back the latch or what was written to them.
    var eventCounter = [UInt8](repeating: 0, count: 4)
    var eventCounterStart: UInt64 = 0
    var systemControl2 = [UInt8](repeating: 0, count: 4)
    // All current diagnostic profiles use the old RTC; newer RTC chips are absent.
    var rtc = RTCSerial()
    var kms = KMS()
    var scc = SCC()
    var dma = DMAController()
    var esp: ESP
    var ethernet = Ethernet()
    var printer = Printer()
    private var videoRetraceDue: UInt64 = 1000
    // Color boards only. NetBSD names these: `NEXT_P_C16_DAC_0` through `_3` at $02018100,
    // the command register `NEXT_P_C16_CMD_REG` at $02018180, and the Warp 9C memory
    // controller's `NEXT_P_DRAM_TIMING` and `NEXT_P_VRAM_TIMING` at $02018190 and $02018198.
    // What the registers do: Brooktree's part answers for the RAMDAC itself in
    // `Bt463.swift`, and the board's decode is the RAMDAC
    // and three bytes at $02018180, $02018190 and $02018198, decode mask $1E1FF. The
    // first is the color video command (bit 0 clears the retrace interrupt, bit 1 arms
    // it for one retrace, bit 2 unblanks); the other two are memory timing storage.
    let color: Bool
    let turbo: Bool
    var tmc: TMC
    var adb = ADB()
    var ramdac = Bt463()
    var colorVideo = [UInt8](repeating: 0, count: 3)
    static let colorVideoInterrupt: UInt32 = 0x0000_2000
    // BMAP data register ($020C0034) bits 31 and 28 both set select the twisted-pair
    // transceiver, both clear thin wire — what NeXTSTEP's driver writes and reads back
    // here. No twisted-pair
    // network is attached, so that selection disconnects Ethernet loopback.
    var twistedPairSelected = false
    // Floppy control/status at $02014108 and the Intel 82077 at $02014100–$02014107,
    // The floppy is at $02014100 in NetBSD's cpu.h, a hundred bytes above SCSI; the
    // decode mask $1E12F is the board's, not the controller's. With a drive connected the
    // registers are `floppy`'s. Without one
    // the controller answers the startup probe only, from the fields below: bit $40 of a
    // control write selects the 82077 instead of SCSI for DMA on non-68030 boards, and
    // as no DMA transfer runs then, the selection is not stored.
    var floppy: Floppy?
    var floppyMainStatus: UInt8 = 0
    var floppyDOR: UInt8 = 0
    var floppyInterrupt = false
    var floppyPollDeadline: UInt64?
    var floppyConfigure: [UInt8]?
    var floppySpecifyRemaining = 0
    var floppyPerpendicularPending = false
    var interruptStatus: UInt32 = 0
    /// The DSP and the board's side of it (`DSPBoard`).
    var dspBoard: DSPBoard
    /// Not hardware: see `ATCFrameCounts`.
    var atcFrameCounts: ATCFrameCounts {
        get { dspBoard.atcFrameCounts }
        set { dspBoard.atcFrameCounts = newValue }
    }
    var interruptMask: UInt32 = 0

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
        tmc.displaySize = screen == .standard ? nil : (screen.width, screen.height)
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
    static let turboMaskZeroBits: UInt32 = 0xC22E_7600

    var systemControl1: UInt32 {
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

    func contains(_ address: UInt32) -> Bool {
        BoardRegisterIO.contains(address, board: self)
    }

    /// The 68030 board is the original cube; the others are its 68040 successors.
    var isCube030: Bool { model != .m68040 }

    mutating func readByte(at address: UInt32) throws -> UInt8 {
        try BoardRegisterIO.readByte(at: address, board: &self)
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32) throws {
        try BoardRegisterIO.writeByte(value, at: address, board: &self)
    }

    /// The DSP's interrupts to the CPU in the interrupt status register: NetBSD cpu.h
    /// NEXT_I_DSP_3 (bit 6, level 3) and NEXT_I_DSP_4 (bit 14, level 4).
    mutating func updateDSPInterrupt() {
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

    mutating func resetFloppy() {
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
