// The host's side of the bus: the settings in the clock chip's memory, keys and pointer, drives,
// network, sound, picture; and what the tests look at. From CLEANROOM_SPEC.md 3.2.6, 3.2.7.
// Manual: none; each accessor hands on to the device that has the matter.

import EmulatorAudio
import EmulatorMedia
import GuestScreen
import MB8795Ethernet
import NeXTBoardFacts
import NeXTDSP
import SCSITargetKit

extension NeXTBus {
    var verboseBoot: Bool {
        get { board.rtc.verboseBoot }
        set { board.rtc.verboseBoot = newValue }
    }

    /// The clock chip's 32 RAM bytes (NVStore keeps them in a file between runs).
    var clockRAM: [UInt8] {
        get { board.rtc.clockRAM }
        set { board.rtc.clockRAM = newValue }
    }

    /// The ROM's whole boot command in NVRAM, kernel arguments included ("sd -s").
    var bootCommand: String {
        get { board.rtc.bootCommand }
        set { board.rtc.bootCommand = newValue }
    }

    /// The ROM's boot device in NVRAM: "sd" or "fd" (StartupDisk.bootDrive).
    var bootDrive: String {
        get { board.rtc.bootDrive }
        set { board.rtc.bootDrive = newValue }
    }

    /// The board's facts, as read when it was made.
    var facts: BoardFacts { board.facts }

    // MARK: - Interrupts

    var interruptLevel: Int { board.interruptLevel }

    /// The interrupt status word. The devices set and clear its bits and a guest can only read
    /// it; the tests put requests here that no device of theirs would raise.
    var pendingInterruptBits: UInt32 {
        get { board.pendingInterruptBits }
        set {
            timing.disturb()
            board.pendingInterruptBits = newValue
        }
    }
    var scsiServices: Int { board.scsiServices }
    mutating func pendingInterruptLevel() -> Int { board.interruptLevel }

    // MARK: - The DSP, for tests

    var dspBoard: DSPBoard { board.dspBoard }
    /// How many microseconds the DSP may now fall behind the board clock.
    var dspHorizon: Int { board.dspHorizon }
    mutating func setDSPFastPaths(score: Bool, phraseCompiler: Bool) {
        timing.disturb()
        board.dspBoard.setFastPaths(score: score, phraseCompiler: phraseCompiler)
    }

    /// The slot's interrupt line follows the NeXTdimension board's request. No deadline depends
    /// on it, so a calm goes on (this is asked after every one of the board's turns).
    mutating func syncSlotInterrupt() {
        guard let request = dimension?.board.ndIRQ else { return }
        board.remoteInterrupt = request
    }

    // MARK: - The host's side of the devices

    mutating func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool) throws {
        timing.disturb()
        try board.key(keycode, modifiers: modifiers, down: down)
    }

    mutating func pressPowerKey() {
        timing.disturb()
        board.pressPowerKey()
    }

    mutating func mouse(dx: Int, dy: Int, left: Bool, right: Bool) {
        timing.disturb()
        board.mouse(dx: dx, dy: dy, left: left, right: right)
    }

    var kmsRecordPending: Bool { board.kmsRecordPending }

    subscript(scsiTarget id: Int) -> SCSITarget? {
        get { board[scsiTarget: id] }
        set {
            var unit = newValue
            unit?.transformRead = readTransform
            timing.disturb()
            board[scsiTarget: id] = unit
        }
    }

    var networkFramesSent: Int { board.networkFramesSent }
    var network: (any NetworkAttachment)? {
        get { board.network }
        set {
            timing.disturb()
            board.network = newValue
        }
    }

    /// Megabits a second.
    var networkSpeed: Int {
        get { board.networkSpeed }
        set {
            timing.disturb()
            board.networkSpeed = newValue
        }
    }

    var floppyHasMedia: Bool? { board.floppyHasMedia }
    var opticalHasMedia: Bool? { board.optical.hasDisk }

    mutating func insertOptical(_ media: Media?) {
        timing.disturb()
        board.insertOptical(media)
    }

    mutating func insertFloppy(_ media: Media?) throws {
        timing.disturb()
        try board.insertFloppy(media)
    }

    /// The real-time clock, in seconds since 1970.
    var clockSeconds: Int {
        get { board.clockSeconds }
        set { board.clockSeconds = newValue }
    }

    var soundSink: SoundBuffer? {
        get { board.soundSink }
        set { board.soundSink = newValue }
    }

    var soundOutputRunning: Bool { board.soundOutputRunning }

    var soundSource: (any SoundSource)? {
        get { board.soundSource }
        set { board.soundSource = newValue }
    }

    var soundInputRunning: Bool { board.soundInputRunning }

    var atcFrameCountsEnabled: Bool {
        get { board.atcFrameCounts.enabled }
        set { board.atcFrameCounts.enabled = newValue }
    }

    var nativeDSP56003: Bool {
        get { board.dspBoard.nativeDSP56003 }
        set { board.dspBoard.nativeDSP56003 = newValue }
    }

    // MARK: - Picture

    /// Pixels from one row of video memory to the next.
    var rowPixels: Int { BusMemory.rowPixels(color: color, turbo: turbo, screen: screen) }

    /// Bytes of video memory, from its start, that hold the picture on the screen.
    var pictureBytes: Int { min(video.count, BusMemory.pictureBytes(color: color, turbo: turbo, screen: screen)) }

    func rgbaFrame() -> [UInt8] { Self.rgba(video: video, color: color, turbo: turbo, screen: screen) }

    static func rgba(video: [UInt8], color: Bool = false, turbo: Bool = false,
                     screen: ScreenSize = .standard) -> [UInt8] {
        BusMemory.rgba(video: video, color: color, turbo: turbo, screen: screen)
    }
}
