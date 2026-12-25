// What the rest of MacXT may ask of a machine without reaching into its bus: the public face
// of `NeXTMachine` beside building it, running it and giving it input (NeXTMachine.swift).
// Written from this package's CLEANROOM_SPEC.md (Part 2).
// Manual: none. This is MacXT's own seam between its machine and its app, not hardware; each
//   member answers from the bus, board or processor as the section CLEANROOM_SPEC.md names
//   for it specifies.

import EmulatorAudio
import GuestScreen
import MB8795Ethernet
import NeXTdimension
import PVBlock

public extension NeXTMachine {
    // MARK: The processor

    var programCounter: UInt32 { cpu.programCounter }
    var isStopped: Bool { cpu.isStopped }
    var registerSnapshot: Processor.Registers { cpu.registerSnapshot }

    /// The 68040 translates addresses (TC bit 15): a kernel has taken over from the boot ROM.
    var translatesAddresses: Bool { cpu.m68040.translationControlRegister & 0x8000 != 0 }

    // MARK: The board

    var machineType: MachineType { MachineType(color: bus.color, turbo: bus.turbo) }
    var color: Bool { bus.color }
    var turbo: Bool { bus.turbo }

    /// The board clock MacXT runs, and the instructions a second of device time is worth.
    var cpuFrequencyMHz: Int { bus.cpuFrequencyMHz }
    var instructionsPerSecond: Int { bus.instructionsPerSecond }
    /// Board clocks one instruction takes after the boot ROM (4 for the 68040, 2 for the 68060).
    var clocksPerInstruction: Int { NeXTBus.clocksPerInstruction(model: bus.model) }

    /// Instructions that take at least `microseconds` of device time at the clock in use now.
    func instructions(forMicroseconds microseconds: Int) -> Int {
        bus.instructions(forMicroseconds: microseconds)
    }

    /// Installed RAM, excluding empty bank windows and mirrored addresses.
    var mainMemoryBytes: Int { bus.ramBanks.installedBytes }
    /// Megabytes installed in each of the four fixed bank windows.
    var ramBankMegabytes: [Int] { bus.ramBanks.megabytes }

    /// SCSI DMA services so far: a change says the guest is in a disk transfer.
    var scsiServices: Int { bus.scsiServices }

    // MARK: Picture

    var screen: ScreenSize { bus.screen }
    /// The CPU board's video memory as it lies; the first `pictureBytes` hold the picture.
    var video: [UInt8] { bus.video }
    var pictureBytes: Int { bus.pictureBytes }
    /// Writes that changed video memory, so far.
    var videoWrites: Int { bus.videoWrites }
    func rgbaFrame() -> [UInt8] { bus.rgbaFrame() }

    /// Pixels from one row of the CPU board's video memory to the next.
    static func rowPixels(color: Bool, turbo: Bool, screen: ScreenSize) -> Int {
        BusMemory.rowPixels(color: color, turbo: turbo, screen: screen)
    }

    /// The NeXTdimension board in slot 2, if the machine has one.
    var dimension: Dimension? { bus.dimension }

    // MARK: Sound

    var soundSink: SoundBuffer? {
        get { bus.soundSink }
        set { bus.soundSink = newValue }
    }

    var soundOutputRunning: Bool { bus.soundOutputRunning }

    /// What the guest records; silence without one.
    var soundSource: (any SoundSource)? {
        get { bus.soundSource }
        set { bus.soundSource = newValue }
    }

    var soundInputRunning: Bool { bus.soundInputRunning }

    var atcFrameCountsEnabled: Bool {
        get { bus.atcFrameCountsEnabled }
        set { bus.atcFrameCountsEnabled = newValue }
    }

    var nativeDSP56003: Bool {
        get { bus.nativeDSP56003 }
        set { bus.nativeDSP56003 = newValue }
    }

    // MARK: Network

    /// How many frames the guest has sent: after one it may be waiting for an answer.
    var networkFramesSent: Int { bus.networkFramesSent }
    var network: (any NetworkAttachment)? {
        get { bus.network }
        set { bus.network = newValue }
    }

    /// Megabits a second.
    var networkSpeed: Int {
        get { bus.networkSpeed }
        set { bus.networkSpeed = newValue }
    }

    // MARK: Clock chip and its RAM

    /// The real-time clock, in seconds since 1970.
    var clockSeconds: Int {
        get { bus.clockSeconds }
        set { bus.clockSeconds = newValue }
    }

    /// The clock chip's 32 RAM bytes, which the ROM uses as NVRAM.
    var clockRAM: [UInt8] {
        get { bus.clockRAM }
        set { bus.clockRAM = newValue }
    }

    var verboseBoot: Bool {
        get { bus.verboseBoot }
        set { bus.verboseBoot = newValue }
    }

    /// The ROM's whole boot command in NVRAM, kernel arguments included.
    var bootCommand: String {
        get { bus.bootCommand }
        set { bus.bootCommand = newValue }
    }

    /// The ROM's boot device in NVRAM: "sd" or "fd".
    var bootDrive: String {
        get { bus.bootDrive }
        set { bus.bootDrive = newValue }
    }

    // MARK: PV disk

    /// MacXT's paravirtual disk (PVBlock), if one is attached.
    var pvBlock: PVBlockDevice? {
        get { bus.pvBlock }
        set { bus.pvBlock = newValue }
    }
}
