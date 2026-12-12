// Clean-room NeXT motherboard state: on-board devices, interrupt status/mask and CPU level,
// SCR1/SCR2, BMAP, device time and reset, written from CLEANROOM_SPEC.md (3.4) only.

import Bt463RAMDAC
import DSP
import EmulatorAudio
import EmulatorMedia
import Intel82077
import MB8795Ethernet
import MC68HC68T1Clock
import NCR53C90SCSI
import NeXTADB
import NeXTDMA
import NeXTHardclock
import NeXTKMS
import NeXTOpticalController
import NeXTPrinterInterface
import NeXTTurboMemoryController
import NeXTdimension
import SCSITargetKit

/// The I/O side of a NeXT motherboard: every device behind the $02xxxxxx window plus the
/// glue state (interrupt registers, SCR1/SCR2, BMAP) that ties them to the CPU.
struct BoardRegisters {
    // Board identity
    let model: CPUModel
    let color: Bool
    let turbo: Bool

    // Plain latches
    var bmap = Self.zeros(64)
    var memoryTiming = Self.zeros(5)
    var brightness = Self.zeros(4)
    var colorVideo = Self.zeros(3)
    var systemControl2 = Self.zeros(4)
    var eventCounter = Self.zeros(4)
    var eventCounterStart: UInt64 = 0
    var twistedPairSelected = false

    // Interrupt registers
    var interruptStatus: UInt32 = 0
    var interruptMask: UInt32 = 0

    // Device time
    var microseconds: UInt64 = 0
    private var nextRetrace: UInt64 = Timing.firstRetrace

    // Devices
    var optical = OpticalController()
    var hardclock = Hardclock()
    var rtc: RTCSerial
    var kms = KMS()
    var scc = SCC()
    var dma = DMAController()
    var esp: ESP
    var ethernet = Ethernet()
    var printer = Printer()
    var tmc: TMC
    var adb = ADB()
    var ramdac = Bt463()
    var dspBoard: DSPBoard

    // Floppy: a real drive, or the bare controller state used when there is none.
    var floppy: Floppy?
    var floppyMainStatus: UInt8 = 0
    var floppyDOR: UInt8 = 0
    var floppyInterruptPending = false
    var floppyPollDeadline: UInt64?
    var floppyConfigureBytes: [UInt8]?
    var floppySpecifyRemaining = 0
    var floppyPerpendicularPending = false

    enum UnsupportedControl: Error, CustomStringConvertible {
        case remoteInterrupt
        var description: String { "Unimplemented SCR2 control: remote interrupt" }
    }

    static let colorRetraceInterrupt: UInt32 = Bit.colorRetrace
    static let turboMaskZeroBits: UInt32 = 0xC22E_7600

    init(model: CPUModel, color: Bool = false, turbo: Bool = false, screen: ScreenSize = .standard,
         rom: [UInt8]? = nil, scsiTargets: [Int: SCSITarget] = [:], floppyDrive: Bool = false) {
        (self.model, self.color, self.turbo) = (model, color, turbo)
        dspBoard = DSPBoard(model: model, turbo: turbo)
        floppy = floppyDrive && model == .m68040 ? Floppy() : nil
        dma.turbo = turbo
        ethernet.turbo = turbo
        kms.revision = turbo ? 1 : 0
        var discarded: UInt32 = 0
        ethernet.reset(interrupts: &discarded)
        tmc = TMC(station: color, color: color)
        tmc.displaySize = screen == .standard ? nil : (screen.width, screen.height)
        rtc = RTCSerial(rom: rom, color: color, turbo: turbo)
        esp = ESP(is53C90A: model == .m68040, targets: scsiTargets)
        systemControl2 = scr2AtReset
        dspBoard.memoryEnable(scr2Byte3: systemControl2[3])
    }

    private static func zeros(_ n: Int) -> [UInt8] { Array(repeating: 0, count: n) }
}

// MARK: - Constants

private enum Bit {
    static let floppy: UInt32 = 0x80
    static let dsp3: UInt32 = 0x40
    static let dsp4: UInt32 = 0x4000
    static let colorRetrace: UInt32 = 0x2000
    static let remote: UInt32 = 0x0001_0000
}

private enum Timing {
    static let firstRetrace: UInt64 = 1_000
    static let retracePeriod: UInt64 = 1_000_000 / 68
    static let second: UInt64 = 1_000_000
}

/// Which pending bits give which CPU level, highest first.
private struct LevelRule {
    let bits: UInt32
    let level: Int
    let needsSCR2Enable: Bool

    static let table = [
        LevelRule(bits: 0xC000_0000, level: 7, needsSCR2Enable: false),
        LevelRule(bits: 0x2000_0000, level: 7, needsSCR2Enable: true),
        LevelRule(bits: 0x3FFC_0000, level: 6, needsSCR2Enable: false),
        LevelRule(bits: 0x0003_8000, level: 5, needsSCR2Enable: false),
        LevelRule(bits: 0x0000_4000, level: 4, needsSCR2Enable: false),
        LevelRule(bits: 0x0000_3FFC, level: 3, needsSCR2Enable: false),
        LevelRule(bits: 0x0000_0002, level: 2, needsSCR2Enable: false),
        LevelRule(bits: 0x0000_0001, level: 1, needsSCR2Enable: false),
    ]
}

// MARK: - Identity and interrupts

extension BoardRegisters {
    var isCube030: Bool { model != .m68040 }

    fileprivate var scr2AtReset: [UInt8] { turbo ? [0, 0, 0x10, 0x80] : [0, 0, 0, 0] }

    var systemControl1: UInt32 {
        switch (turbo, model == .m68040, color) {
        case (true, _, true): 0xF000_4000
        case (true, _, false): 0x0000_4000
        case (false, true, true): 0x0001_3052
        case (false, true, false): 0x0001_2052
        case (false, false, _): 0x0001_0152
        }
    }

    var interruptLevel: Int {
        let pending = interruptStatus & interruptMask
        let nmiEnabled = systemControl2[2] & 0x80 != 0
        let hit = LevelRule.table.first { rule in
            pending & rule.bits != 0 && (!rule.needsSCR2Enable || nmiEnabled)
        }
        return hit?.level ?? 0
    }

    var remoteInterrupt: Bool {
        get { interruptStatus & Bit.remote != 0 }
        set { raise(Bit.remote, newValue) }
    }

    fileprivate mutating func raise(_ bits: UInt32, _ on: Bool) {
        interruptStatus = on ? interruptStatus | bits : interruptStatus & ~bits
    }

    mutating func updateDSPInterrupt() {
        let lines = dspBoard.cpuInterrupts(scr2: systemControl2, bmapEnables: bmap[0x0C])
        raise(Bit.dsp3, lines.0)
        raise(Bit.dsp4, lines.1)
    }
}

// MARK: - Byte access (decoded in BoardRegisterIO)

extension BoardRegisters {
    func contains(_ address: UInt32) -> Bool { BoardRegisterIO.contains(address, model: model, color: color, turbo: turbo) }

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
        let isADBLong = turbo && ADB.contains(address) && address & 3 == 0
        if !isADBLong { return false }
        if adb.writeLong(value, register: address & 0xFF, interrupts: &interruptStatus) { return true }
        throw NeXTBusError(address: address, write: true)
    }

    mutating func writeKMSData(_ value: UInt32) throws {
        try kms.writeData(value, interrupts: &interruptStatus)
    }

    mutating func writePrinterData(_ value: UInt32) throws {
        try printer.writeData(value, interrupts: &interruptStatus)
    }

    func readDMALong(at address: UInt32) -> UInt32? {
        let offset = address &- 0x0200_0000
        if turbo, offset < 0x2_0000, offset & 0x1_EFFF == 0x4050 { return dma.ethernetSavedLimit }
        guard let slot = DMAController.register(at: address) else { return nil }
        return dma.readLong(channel: slot.channel, register: slot.register)
    }

    mutating func writeDMALong(_ value: UInt32, at address: UInt32) throws -> Bool {
        guard let slot = DMAController.register(at: address) else { return false }
        try dma.writeLong(value, channel: slot.channel, register: slot.register, interrupts: &interruptStatus)
        return true
    }

    /// The 68030 board's byte-wide view of a channel CSR.
    private func cube030CSRChannel(_ address: UInt32) -> Int? {
        guard isCube030, let slot = DMAController.register(at: address), case .csr = slot.register else { return nil }
        return slot.channel
    }

    /// Changes nothing; `mutating` so that a device read does not copy the board to ask
    /// (see `outlook`).
    mutating func readDMAByte(at address: UInt32) -> UInt8? {
        cube030CSRChannel(address).map { UInt8(truncatingIfNeeded: dma.readLong(channel: $0, register: .csr) >> 24) }
    }

    mutating func writeDMAByte(_ value: UInt8, at address: UInt32) throws -> Bool {
        guard let channel = cube030CSRChannel(address) else { return false }
        try dma.writeLong(UInt32(value) << 16, channel: channel, register: .csr, interrupts: &interruptStatus)
        return true
    }
}

// MARK: - Host input, sound, serial

extension BoardRegisters {
    mutating func key(_ keycode: UInt8, modifiers: UInt8, down: Bool) throws {
        try kms.key(keycode, modifiers: modifiers, down: down, interrupts: &interruptStatus)
    }

    mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool) {
        kms.mouse(dx: dx, dy: dy, left: left, right: right, interrupts: &interruptStatus)
    }

    var keyboardMouseRecordPending: Bool { kms.recordPending }
    var soundOutputRunning: Bool { kms.soundOutActive }

    var soundSink: SoundBuffer? {
        get { kms.sink }
        set { kms.sink = newValue }
    }

    mutating func soundMicrosecond(ram: [UInt8]) {
        kms.soundOutMicrosecond(dma: &dma, ram: ram, interrupts: &interruptStatus)
    }

    var sccDMAActive: Bool { scc.transmitRequest && dma.sccTransmitReady }

    mutating func sccMicrosecond(ram: [UInt8]) {
        guard let byte = dma.sccTransmitByte(ram: ram, interrupts: &interruptStatus) else { return }
        scc.transmitRequested(byte, interrupts: &interruptStatus)
    }

    var atcFrameCounts: ATCFrameCounts {
        get { dspBoard.atcFrameCounts }
        set { dspBoard.atcFrameCounts = newValue }
    }

    var dspActive: Bool { dspBoard.isActive(dmaReady: dma.dspReady) }

    mutating func dspMicrosecond(ram: inout [UInt8]) {
        dspBoard.microsecond(dma: &dma, ram: &ram, interrupts: &interruptStatus)
        updateDSPInterrupt()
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

    var scsiQuiet: Bool { esp.dmaIdle && dma.scsiIdle }

    mutating func scsiIO(ram: inout [UInt8]) throws {
        if esp.takeDMAFlush() { try dma.scsiFlush(ram: &ram, interrupts: &interruptStatus) }
        let burst: Bool
        switch (esp.dmaWrites, esp.dmaWrites && esp.dmaWritePrologue()) {
        case (true, true):
            burst = try dma.scsiSend(accept: { esp.dmaAccept($0) }, ram: ram, interrupts: &interruptStatus)
        case (true, false):
            burst = false
        default:
            burst = try dma.scsiReceive(nextByte: { esp.dmaByte() }, ram: &ram, interrupts: &interruptStatus)
        }
        esp.dmaServiceComplete(filledBurst: burst, interrupts: &interruptStatus)
    }

    var opticalECCPending: Bool { optical.eccPending }

    mutating func opticalECCStep(ram: inout [UInt8]) throws -> Bool {
        if !optical.eccPending { return false }
        try optical.eccStep(dma: &dma, ram: &ram, interrupts: &interruptStatus)
        return true
    }

    var floppyHasMedia: Bool? { floppy?.hasMedia }

    mutating func insertFloppy(_ media: Media?) throws {
        guard let media else { return floppy?.eject() ?? () }
        try floppy?.insert(media)
    }

    var floppyEventDue: Bool { floppy?.deadline.map { microseconds >= $0 } ?? false }

    mutating func floppyEvent(ram: inout [UInt8]) throws {
        try floppy?.event(now: microseconds, dma: &dma, ram: &ram, interrupts: &interruptStatus)
    }
}

// MARK: - Network

extension BoardRegisters {
    var network: (any NetworkAttachment)? {
        get { ethernet.network }
        set { ethernet.network = newValue }
    }

    var networkSpeed: Int {
        get { ethernet.megabitsPerSecond }
        set { ethernet.megabitsPerSecond = newValue }
    }

    mutating func ethernetPassWanted() -> Int? {
        let kicked = dma.ethernetStarted || ethernet.modeWritten
        guard kicked else { return nil }
        (dma.ethernetStarted, ethernet.modeWritten) = (false, false)
        return ethernet.megabitsPerSecond > 10 ? ethernet.pace : nil
    }

    mutating func ethernetIO(ram: inout [UInt8]) throws -> Int? {
        let link = ethernet.link(twistedPair: twistedPairSelected, thinWireOnly: model != .m68040)
        return try ethernet.io(link: link, now: microseconds, dma: &dma, ram: &ram, interrupts: &interruptStatus)
    }
}

// MARK: - Device time

extension BoardRegisters {
    /// No array: this runs before every quiet stretch, and allocating here cost the
    /// emulation loop measurably.
    private var quietMicroseconds: Int {
        mutating get {
            let now = microseconds
            var soonest = min(nextRetrace, now + Timing.second - now % Timing.second)
            if kms.soundOutActive { soonest = min(soonest, now + UInt64(kms.soundOutQuietMicroseconds)) }
            if dspActive || sccDMAActive { soonest = min(soonest, now + 1) }
            if let due = floppyPollDeadline { soonest = min(soonest, due) }
            if let due = floppy?.deadline { soonest = min(soonest, due) }
            if let due = hardclock.deadline { soonest = min(soonest, due) }
            if esp.selectionRemaining > 0 { soonest = min(soonest, now + UInt64(esp.selectionRemaining)) }
            return soonest > now ? Int(soonest - now) : 1
        }
    }

    /// What device time goes by to tell how long nothing is due.
    struct Outlook {
        let quietMicroseconds: Int
        let opticalECCPending: Bool
        let scsiQuiet: Bool
    }

    /// Changes nothing. `mutating` so that it is reached in place: asked of the board
    /// inside the bus otherwise, all 1.4 KB of the board are copied first, and this is
    /// asked before every batch of instructions.
    var outlook: Outlook {
        mutating get {
            Outlook(quietMicroseconds: quietMicroseconds, opticalECCPending: opticalECCPending, scsiQuiet: scsiQuiet)
        }
    }

    mutating func pass(quietMicroseconds count: Int) {
        microseconds += UInt64(count)
        esp.pass(quietMicroseconds: count)
        kms.passSoundOut(quietMicroseconds: count)
    }

    mutating func advanceMicrosecond() {
        microseconds += 1
        if microseconds % Timing.second == 0 { rtc.advanceSecond() }
        if microseconds >= nextRetrace {
            nextRetrace += Timing.retracePeriod
            retrace()
        }
        if let due = floppyPollDeadline, microseconds >= due { firePoll() }
        esp.advanceMicrosecond(interrupts: &interruptStatus)
        hardclock.advance(now: microseconds, interrupts: &interruptStatus)
    }

    private mutating func retrace() {
        if turbo { return tmc.videoRetrace(interrupts: &interruptStatus) }
        if !color { return dma.videoRetrace(interrupts: &interruptStatus) }
        guard colorVideo[0] & 0x02 != 0 else { return }
        interruptStatus |= Bit.colorRetrace
        colorVideo[0] &= 0xFD
    }

    private mutating func firePoll() {
        floppyPollDeadline = nil
        floppyMainStatus = floppyMainStatus & 0xF0 | 0x80
        floppyInterruptPending = true
        interruptStatus |= Bit.floppy
    }
}

// MARK: - Reset

extension BoardRegisters {
    mutating func resetFloppy() {
        floppy?.reset(interrupts: &interruptStatus)
        floppyDOR = 0
        floppyConfigureBytes = nil
        floppySpecifyRemaining = 0
        floppyPerpendicularPending = false
        floppyPollDeadline = nil
        floppyInterruptPending = false
        interruptStatus &= ~Bit.floppy
    }

    mutating func reset() {
        resetFloppy()
        (bmap, memoryTiming, brightness) = (Self.zeros(64), Self.zeros(5), Self.zeros(4))
        optical.reset(interrupts: &interruptStatus)
        hardclock.reset()
        systemControl2 = scr2AtReset
        rtc.reset()
        kms.reset()
        dma.reset()
        interruptStatus = 0
        scc.reset(interrupts: &interruptStatus)
        esp.reset(interrupts: &interruptStatus)
        printer.reset(interrupts: &interruptStatus)
        nextRetrace = microseconds + Timing.firstRetrace
        colorVideo[0] = 0
        tmc.reset()
        adb = ADB()
        ethernet.reset(interrupts: &interruptStatus)
        twistedPairSelected = false
        interruptMask = 0
        dspBoard.reset(scr2Byte3: systemControl2[3])
    }
}
