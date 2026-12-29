// Historical origin credit: Previous NeXT Emulator and its contributors. MacXT's
// original board-register implementation carried Previous's Turbo mask 0xC22E7600
// (MacXT 4f9cee8, Sources/MacXT/BoardRegisters.swift:158-160; Previous r1901,
// src/sysReg.c:589-591). This records the device layer's history, not a claim that
// this rewritten file still contains that mask or that shared hardware rules prove copying.
// Previous's readme.previous.txt:588 (r1901) names Andreas Grabher, Simon Schubiger
// and Gilles Fétis as project authors; these are project-level, not per-file credits.
// Upstream: https://svn.code.sf.net/p/previous/code/!svn/bc/1901/trunk/src/sysReg.c
// Existing license notices and the hardware references below remain applicable.
//
// NeXT motherboard state: on-board devices, interrupt status/mask and CPU level,
// SCR1/SCR2, BMAP, device time and reset, written from CLEANROOM_SPEC.md (3.4).
// Manual: for the interrupt bits and the level each belongs to, NeXT's m68k/intr.h (1991, on
//   the NeXTSTEP 3.3 Developer disc); for the fields of the two system control registers, the
//   tables of the ROMs' own monitor (its `s` command); for the NeXTstation Color's video
//   command register, NeXT's m68k/dev video header (C16_CMD_...); for register addresses,
//   NetBSD sys/arch/next68k/include/cpu.h; MC68040UM section 8 (interrupt levels). What the
//   guests were measured to use of the glue registers: CLEANROOM_SPEC.md Part 6.

import Bt463RAMDAC
import EmulatorAudio
import EmulatorMedia
import GuestScreen
import Intel82077
import MB8795Ethernet
import MC68HC68T1Clock
import NCR53C90SCSI
import NeXTADB
import NeXTBoardFacts
import NeXTDMA
import NeXTDSP
import NeXTHardclock
import NeXTKMS
import NeXTOpticalController
import NeXTPrinterInterface
import NeXTSerial
import NeXTTurboMemoryController
import SCSITargetKit

/// The I/O side of a NeXT motherboard: every device behind the $02xxxxxx window plus the
/// glue state (interrupt registers, SCR1/SCR2, BMAP) that ties them to the CPU.
struct BoardRegisters {
    // Board identity: the two flags the decode asks on every access, and the board's other
    // facts (NeXTcube, NeXTstation), read here once.
    let color: Bool
    let turbo: Bool
    let facts: BoardFacts

    // Plain latches
    var bmap = Self.zeros(64)
    var memoryTiming = Self.zeros(5)
    var brightness: UInt8 = 0
    /// The NeXTstation Color's video command and its memory controller's two timing bytes.
    var colorVideo = Self.zeros(3)
    var systemControl2 = Self.zeros(4)
    /// The event counter as its first byte last latched it: 20 bits of microseconds.
    var eventLatch: UInt32 = 0
    var twistedPair = false

    // Interrupt registers
    var pendingInterruptBits: UInt32 = 0
    /// SCSI DMA services so far, and the optical drive's: the emulator does not sleep through a disk wait.
    private(set) var scsiServices = 0
    var irqMask: UInt32 = 0

    // Device time
    var microseconds: UInt64 = 0
    private var nextRetrace: UInt64 = Timing.retracePeriod

    // Devices
    var optical: OpticalController
    var hardclock = Hardclock()
    var rtc: RTCSerial
    var kms = KMS()
    var scc = SerialPorts()
    var dma = DMAController()
    var esp: ESP
    var ethernet = Ethernet()
    var printer = Printer()
    var tmc: TMC
    var adb = ADB()
    var ramdac = Bt463()
    var dspBoard: DSPBoard
    /// The board microsecond the DSP has run up to; it may fall behind (`syncDSP`).
    var dspSyncedAt: UInt64 = 0
    /// How many microseconds the DSP may fall behind while it keeps to itself.
    var dspHorizon = 1

    // Floppy: the controller with its drive, or the controller alone when there is none.
    var floppy: Floppy

    enum UnsupportedControl: Error, CustomStringConvertible {
        case remoteInterrupt
        var description: String { "Unimplemented SCR2 control: remote interrupt" }
    }

    static let retraceIRQ: UInt32 = Bit.colorRetrace
    static let powerIRQ: UInt32 = Bit.power

    init(color: Bool = false, turbo: Bool = false, screen: ScreenSize = .standard,
         scsiTargets: [Int: SCSITarget] = [:], floppyDrive: Bool = false, opticalDrive: Bool = false, ramBanks: RAMBanks? = nil) {
        (self.color, self.turbo) = (color, turbo)
        facts = MachineType(color: color, turbo: turbo).facts
        dspBoard = DSPBoard(turbo: turbo, clockMHz: NeXTBus.dspClockMHz)
        floppy = Floppy(drive: floppyDrive)
        // Only the NeXTcube has room for one and a kernel that looks for it.
        optical = OpticalController(drive: opticalDrive && !color && !turbo)
        dma.turbo = turbo
        ethernet.turbo = turbo
        kms.revision = facts.kmsRevision
        var discarded: UInt32 = 0
        ethernet.reset(interrupts: &discarded)
        tmc = TMC(station: color, color: color)
        tmc.displaySize = screen == .standard ? nil : (screen.width, screen.height)
        var memoryCode = facts.memoryCode
        if let ramBanks {
            memoryCode = 0
            // MacXT2 ParameterMemory's three-bit size fields; retain this board's
            // measured parity flags only for populated banks (Turbo has none).
            for (bank, megabytes) in ramBanks.megabytes.enumerated() where megabytes != 0 {
                let ratio = ramBanks.windowBytes / (megabytes << 20)
                let kind = (color || turbo ? 1 : 5) + (ratio == 1 ? 0 : ratio == 4 ? 1 : 2)
                memoryCode |= UInt16(kind) << (3 * bank)
                memoryCode |= facts.memoryCode & (UInt16(1) << (12 + bank))
            }
            dma.ramBanks = ramBanks
        }
        rtc = RTCSerial(memoryCode: memoryCode)
        esp = ESP(targets: scsiTargets)
        systemControl2 = scr2AtReset
        dspBoard.memoryEnable(scr2Byte3: systemControl2[3])
    }

    private static func zeros(_ n: Int) -> [UInt8] { Array(repeating: 0, count: n) }
}

// MARK: - Constants

private enum Bit {
    /// The DSP's interrupt (NeXT's I_DSP, level 4).
    static let dsp: UInt32 = 0x4000
    static let colorRetrace: UInt32 = 0x2000
    /// NeXT's I_POWER, level 3: the clock chip.
    static let power: UInt32 = 0x0004
    /// NeXT's I_DISK, on the boards without colour the same line.
    static let disk: UInt32 = 0x2000
    static let remote: UInt32 = 0x0001_0000
}

private enum Timing {
    /// The display's 68 pictures a second.
    static let retracePeriod: UInt64 = 1_000_000 / 68
    static let second: UInt64 = 1_000_000
}

/// NeXT's m68k/intr.h: the status word is seven fields, one a level, from its most
/// significant bit down (I_IPL7_BASE 0, I_IPL7_BITS 2; I_IPL6_BASE 2, I_IPL6_BITS 12; ...).
private enum InterruptLevels {
    private static let fields: [(level: UInt8, bits: Int)] = [(7, 2), (6, 12), (5, 3), (4, 1), (3, 12), (2, 1), (1, 1)]

    /// The level of each bit, by how many zero bits lie above it; the last entry is for no
    /// bit at all.
    static let byLeadingZeros: [UInt8] = fields.flatMap { [UInt8](repeating: $0.level, count: $0.bits) } + [0]

    /// I_TIMER, I(6,0,29).
    static let timer: UInt32 = 1 << 29
}

/// Bits of system control register 2 by the names the ROMs' monitor gives them.
enum SCR2 {
    /// "timeripl7", bit 15: the system timer interrupts at level 7 instead of 6.
    static let timerOnLevel7: UInt8 = 0x80      // of byte 2
    /// "rtce", "rtclk", "rtdata", bits 8 to 10: the clock chip's serial lines.
    static let clockEnable: UInt8 = 0x01, clockClock: UInt8 = 0x02, clockData: UInt8 = 0x04     // of byte 2
    /// "softint1", "softint2", bits 24 and 25.
    static let softwareInterrupts: UInt8 = 0x03 // of byte 0
    /// "rpi", bit 26: the remote (NextBus) interrupt.
    static let remoteInterrupt: UInt8 = 0x04    // of byte 0
}

// MARK: - Identity and interrupts

extension BoardRegisters {
    fileprivate var scr2AtReset: [UInt8] {
        (0..<4).map { UInt8(truncatingIfNeeded: facts.scr2Reset >> (24 - 8 * $0)) }
    }

    var systemControl1: UInt32 { facts.systemControl1 }

    var interruptLevel: Int {
        let pending = pendingInterruptBits & (irqMask | 0x0002_0000)
        if pending & InterruptLevels.timer != 0 && systemControl2[2] & SCR2.timerOnLevel7 != 0 { return 7 }
        return Int(InterruptLevels.byLeadingZeros[pending.leadingZeroBitCount])
    }

    var remoteInterrupt: Bool {
        get { pendingInterruptBits & Bit.remote != 0 }
        set { raise(Bit.remote, newValue) }
    }

    fileprivate mutating func raise(_ bits: UInt32, _ on: Bool) {
        pendingInterruptBits = on ? pendingInterruptBits | bits : pendingInterruptBits & ~bits
    }

    mutating func updateDSPInterrupt() {
        raise(Bit.dsp, dspBoard.interruptsCPU(scr2: systemControl2, bmap: bmap[0x0C]))
    }
}

// MARK: - Byte access (decoded in BoardRegisterIO)

extension BoardRegisters {
    /// Reads a register byte only if the address holds one, so that the bus does not have to
    /// decode the address a second time to learn whether it does.
    mutating func readByteIfMapped(at address: UInt32) throws -> UInt8? {
        try BoardRegisterIO.readByteIfMapped(at: address, board: &self)
    }

    /// Writes a register byte only if the address holds one.
    mutating func writeByteIfMapped(_ value: UInt8, at address: UInt32) throws -> Bool {
        try BoardRegisterIO.writeByteIfMapped(value, at: address, board: &self)
    }

    mutating func readByte(at address: UInt32) throws -> UInt8 {
        try BoardRegisterIO.readByte(at: address, board: &self)
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32) throws {
        try BoardRegisterIO.writeByte(value, at: address, board: &self)
    }
}

// MARK: - Long-word ports

extension BoardRegisters {
    mutating func writeADBLong(_ value: UInt32, at address: UInt32) throws -> Bool {
        guard turbo, address & 3 == 0, let register = ADB.register(address) else { return false }
        try adb.writeLong(value, register: register)
        return true
    }

    mutating func writeKMSData(_ value: UInt32) throws {
        try kms.writeData(value, interrupts: &pendingInterruptBits)
    }

    mutating func writePrinterData(_ value: UInt32) throws {
        printer.writeData(value)
    }

    /// Changes nothing; `mutating` so that the board is not copied to ask it.
    mutating func readDMALong(at address: UInt32) -> UInt32? {
        // The turbo kernels read the Ethernet receive channel's saved limit here.
        if turbo, address == 0x0200_4050 { return dma.rxLimit }
        guard let slot = DMAController.register(at: address) else { return nil }
        return dma.longRead(channel: slot.channel, register: slot.register)
    }

    mutating func writeDMALong(_ value: UInt32, at address: UInt32) throws -> Bool {
        guard let slot = DMAController.register(at: address) else { return false }
        try dma.writeLong(value, channel: slot.channel, register: slot.register, interrupts: &pendingInterruptBits)
        if slot.channel == .disk { optical.channelChanged(now: microseconds) }
        return true
    }
}

// MARK: - Host input, sound, serial

extension BoardRegisters {
    mutating func key(_ keycode: UInt8, modifiers: UInt8, down: Bool) throws {
        try kms.key(keycode, modifiers: modifiers, down: down, interrupts: &pendingInterruptBits)
    }

    mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool) {
        kms.mouse(dx: dx, dy: dy, left: left, right: right, interrupts: &pendingInterruptBits)
    }

    mutating func pressPowerKey() {
        rtc.pressPowerKey()
        updateClockInterrupt()
    }

    /// After anything that may have changed the clock chip's interrupt pin.
    mutating func updateClockInterrupt() {
        if rtc.interrupts { pendingInterruptBits |= Bit.power } else { pendingInterruptBits &= ~Bit.power }
    }

    var kmsRecordPending: Bool { kms.recordPending }
    var soundOutputRunning: Bool { kms.soundOutActive }
    var soundInputRunning: Bool { kms.soundInActive }

    var soundSink: SoundBuffer? {
        get { kms.sink }
        set { kms.sink = newValue }
    }

    var soundSource: (any SoundSource)? {
        get { kms.source }
        set { kms.source = newValue }
    }

    mutating func soundInMicrosecond(ram: inout [UInt8]) {
        kms.soundInMicrosecond(dma: &dma, ram: &ram, interrupts: &pendingInterruptBits)
    }

    mutating func soundMicrosecond(ram: [UInt8]) {
        kms.soundOutMicrosecond(dma: &dma, ram: ram, interrupts: &pendingInterruptBits)
    }

    var sccDMAActive: Bool { mutating get { scc.transmitRequest && dma.sccTransmitReady } }

    mutating func sccMicrosecond(ram: [UInt8]) {
        guard let byte = dma.sccTransmitByte(ram: ram, interrupts: &pendingInterruptBits) else { return }
        scc.transmitRequested(byte, interrupts: &pendingInterruptBits)
    }

    var atcFrameCounts: ATCFrameCounts {
        get { dspBoard.atcFrameCounts }
        set { dspBoard.atcFrameCounts = newValue }
    }

    // MARK: DSP time: an adaptive horizon
    //
    // With a DMA channel armed for it, the DSP moves bytes to and from RAM every microsecond
    // and runs in step with the board. Otherwise only the host port and its two interrupt
    // lines can see it, so it is allowed to fall behind the board clock by up to `dspHorizon`
    // microseconds and catch up in one go when anything looks: a host port access, SCR2, a
    // reset, a channel being armed, or the horizon running out. The catch-up runs the owed
    // microseconds exactly as they would have run, so the DSP ends in the same state; only
    // the CPU sees its interrupt lines up to a horizon later. The horizon doubles while
    // those lines stay put and falls back to one microsecond the moment they move, so a DSP
    // talking to the host keeps step and a DSP computing on its own runs in long slices
    // without holding the 68040 to one-microsecond batches.

    static let dspHorizonLimit = 64

    /// Needs every microsecond as it comes: bytes can move between it and RAM.
    var dspActive: Bool { mutating get { dma.dspReady && (dspBoard.runsFree || dspBoard.waitsForDMA) } }

    /// Running with no DMA armed, so free to fall behind.
    var dspRunsAlone: Bool { mutating get { dspBoard.runsFree && !dma.dspReady } }

    /// The horizon has run out.
    var dspDue: Bool { mutating get { dspRunsAlone && microseconds >= dspSyncedAt + UInt64(dspHorizon) } }

    mutating func dspMicrosecond(ram: inout [UInt8]) throws {
        syncDSP(through: microseconds - 1)
        try dspBoard.microsecond(dma: &dma, ram: &ram, interrupts: &pendingInterruptBits)
        dspSyncedAt = microseconds
        updateDSPInterrupt()
    }

    /// Brings the DSP up to the board clock before anything looks at it.
    mutating func syncDSP() { syncDSP(through: microseconds) }

    private mutating func syncDSP(through time: UInt64) {
        guard time > dspSyncedAt else { return }
        let owed = Int(time - dspSyncedAt)
        dspSyncedAt = time
        guard dspBoard.runsFree else { return }
        let before = pendingInterruptBits & Bit.dsp
        dspBoard.catchUp(microseconds: owed)
        updateDSPInterrupt()
        let moved = pendingInterruptBits & Bit.dsp != before
        dspHorizon = moved ? 1 : min(dspHorizon * 2, Self.dspHorizonLimit)
    }

    var clockSeconds: Int {
        get { rtc.seconds }
        set { rtc.seconds = newValue }
    }
}

// MARK: - Storage devices

extension BoardRegisters {
    subscript(scsiTarget id: Int) -> SCSITarget? {
        get { esp[target: id] }
        set { esp[target: id] = newValue }
    }

    var scsiQuiet: Bool { mutating get { esp.dmaIdle && dma.scsiIdle } }

    mutating func scsiIO(ram: inout [UInt8]) throws {
        scsiServices &+= 1
        if esp.takeFlushRequest() { try dma.scsiFlush(ram: &ram, interrupts: &pendingInterruptBits) }
        if esp.dmaSending {
            if esp.dmaEnabled { _ = try dma.scsiSend(acceptBytes: { esp.dmaOut($0, count: $1) }, ram: ram, interrupts: &pendingInterruptBits) }
        } else {
            _ = try dma.scsiReceive(nextBytes: { esp.dmaIn(atMost: $0) }, ram: &ram, interrupts: &pendingInterruptBits)
        }
        esp.dmaPassed(interrupts: &pendingInterruptBits)
    }

    /// The optical storage processor has a block to move and may now be able to.
    var opticalWaiting: Bool { optical.wantsService }

    mutating func opticalService(ram: inout [UInt8]) {
        optical.service(now: microseconds, dma: &dma, ram: &ram, interrupts: &pendingInterruptBits)
        updateOpticalInterrupt()
    }

    var opticalEventDue: Bool { optical.deadline.map { microseconds >= $0 } ?? false }

    mutating func opticalEvent(ram: inout [UInt8]) {
        scsiServices &+= 1
        opticalService(ram: &ram)
    }

    mutating func writeOptical(_ value: UInt8, register: Int) {
        optical.writeByte(value, register: register, now: microseconds)
        updateOpticalInterrupt()
    }

    mutating func insertOptical(_ disk: Media?) {
        optical.insert(disk, now: microseconds)
        updateOpticalInterrupt()
    }

    private mutating func updateOpticalInterrupt() {
        guard let on = optical.interrupts else { return }
        if on { pendingInterruptBits |= Bit.disk } else { pendingInterruptBits &= ~Bit.disk }
    }

    var floppyHasMedia: Bool? { floppy.hasDrive ? floppy.hasMedia : nil }

    mutating func insertFloppy(_ media: Media?) throws {
        guard floppy.hasDrive else { return }
        guard let media else { return floppy.eject() }
        try floppy.insert(media)
    }

    var floppyEventDue: Bool { floppy.deadline.map { microseconds >= $0 } ?? false }

    mutating func floppyEvent(ram: inout [UInt8]) throws {
        try floppy.event(now: microseconds, dma: &dma, ram: &ram, interrupts: &pendingInterruptBits)
    }
}

// MARK: - Network

extension BoardRegisters {
    var networkFramesSent: Int { ethernet.framesSent }
    var network: (any NetworkAttachment)? {
        get { ethernet.network }
        set { ethernet.network = newValue }
    }

    var networkSpeed: Int {
        get { ethernet.megabitsPerSecond }
        set { ethernet.megabitsPerSecond = newValue }
    }

    /// Whether the guest wrote a CSR of an Ethernet channel or a mode register of the chip since
    /// this was last asked: it may have started a transfer.
    mutating func takeEthernetStart() -> Bool {
        defer { (dma.ethernetStarted, ethernet.modeWritten) = (false, false) }
        return dma.ethernetStarted || ethernet.modeWritten
    }

    /// Answers the microseconds until the chip is to be attended to again.
    mutating func attendEthernet(ram: inout [UInt8]) throws -> Int {
        let link = ethernet.link(twistedPair: twistedPair)
        return try ethernet.attend(link: link, now: microseconds, dma: &dma, ram: &ram, interrupts: &pendingInterruptBits)
    }
}

// MARK: - Device time

extension BoardRegisters {
    /// The event counter. Reading its first byte latches the count; the three after it are
    /// its 20 bits.
    @inline(__always) mutating func eventCounterByte(_ lane: Int) -> UInt8 {
        if lane == 0 { eventLatch = UInt32(truncatingIfNeeded: microseconds) & 0xF_FFFF }
        return UInt8(truncatingIfNeeded: eventLatch >> UInt32(24 - 8 * lane))
    }

    /// No array: this runs before every quiet stretch, and allocating here cost the
    /// emulation loop measurably.
    ///
    /// The devices' getters asked from here are `mutating`, so that they are reached in place:
    /// handed `self.dspBoard` (1 KB) or `self.dma` by value, the compiler copied them to the
    /// stack first, at every call (a quarter of all samples in a boot).
    private var quietMicroseconds: Int {
        mutating get {
            let now = microseconds
            var soonest = min(nextRetrace, now + Timing.second - now % Timing.second)
            if kms.soundOutActive { soonest = min(soonest, now + UInt64(kms.soundOutQuietMicroseconds)) }
            if kms.soundInActive { soonest = min(soonest, now + UInt64(kms.soundInQuietMicroseconds)) }
            if dspActive || sccDMAActive { soonest = min(soonest, now + 1) }
            if dspRunsAlone { soonest = min(soonest, max(now + 1, dspSyncedAt + UInt64(dspHorizon))) }
            if let due = floppy.deadline { soonest = min(soonest, due) }
            if let due = optical.deadline { soonest = min(soonest, due) }
            if let due = hardclock.deadline { soonest = min(soonest, due) }
            if esp.selectionRemaining > 0 { soonest = min(soonest, now + UInt64(esp.selectionRemaining)) }
            return soonest > now ? Int(soonest - now) : 1
        }
    }

    /// What device time goes by to tell how long nothing is due.
    struct Outlook {
        let quietMicroseconds: Int
        let scsiQuiet: Bool
        var opticalWaiting: Bool = false
    }

    /// Changes nothing. `mutating` so that it is reached in place: asked of the board
    /// inside the bus otherwise, all 1.4 KB of the board are copied first, and this is
    /// asked before every batch of instructions.
    var outlook: Outlook {
        mutating get {
            // Busy SCSI requires the next instruction; other deadlines cannot shorten it.
            guard scsiQuiet else { return Outlook(quietMicroseconds: 1, scsiQuiet: false, opticalWaiting: opticalWaiting) }
            return Outlook(quietMicroseconds: quietMicroseconds, scsiQuiet: true, opticalWaiting: opticalWaiting)
        }
    }

    mutating func pass(quietMicroseconds count: Int) {
        microseconds += UInt64(count)
        esp.pass(quietMicroseconds: count)
        kms.passSoundOut(quietMicroseconds: count)
        kms.passSoundIn(quietMicroseconds: count)
    }

    mutating func advanceMicrosecond() {
        microseconds += 1
        if microseconds % Timing.second == 0 { rtc.advanceSecond() }
        if microseconds >= nextRetrace {
            nextRetrace += Timing.retracePeriod
            retrace()
        }
        esp.advanceMicrosecond(interrupts: &pendingInterruptBits)
        hardclock.advance(now: microseconds, interrupts: &pendingInterruptBits)
    }

    private mutating func retrace() {
        switch facts.retraceSource {
        case .memoryController:
            tmc.videoRetrace(interrupts: &pendingInterruptBits)
        case .videoDMA:
            dma.videoRetrace(interrupts: &pendingInterruptBits)
        case .colorVideo:
            // NeXT's C16_CMD_INTRENA.
            if colorVideo[0] & 0x02 != 0 { pendingInterruptBits |= Bit.colorRetrace }
        }
    }
}

// MARK: - Reset

extension BoardRegisters {
    mutating func reset() {
        floppy.reset(interrupts: &pendingInterruptBits)
        (bmap, memoryTiming, brightness) = (Self.zeros(64), Self.zeros(5), 0)
        optical.reset()
        hardclock.reset()
        systemControl2 = scr2AtReset
        rtc.reset()
        kms.reset()
        dma.reset()
        pendingInterruptBits = 0
        scc.reset(interrupts: &pendingInterruptBits)
        esp.reset(interrupts: &pendingInterruptBits)
        printer.reset()
        nextRetrace = microseconds + Timing.retracePeriod
        colorVideo[0] = 0
        tmc.reset()
        adb = ADB()
        ethernet.reset(interrupts: &pendingInterruptBits)
        twistedPair = false
        irqMask = 0
        syncDSP()
        dspBoard.reset(scr2Byte3: systemControl2[3])
    }
}
