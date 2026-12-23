// The NeXT machine: a processor and a bus, how they are made and reset, and its drives. How it
// runs is RunLoop.swift and WaitLoop.swift; input HostInput.swift; shutting down
// ShutdownWatch.swift; what the app may ask of it MachineAccess.swift. Written from
// CLEANROOM_SPEC.md (3.8) only.
// Manual: none; the processor is the M68K package's (MC68040UM).

import EmulatorMedia
import Foundation
import GuestPatches
import GuestScreen
import M68K
import NeXTdimension
import SCSITargetKit

// MARK: - The machine

public final class NeXTMachine {
    public enum Drive: Sendable, Hashable, CaseIterable { case cdROM, floppy, optical }

    public let model: CPUModel
    /// The processor core actually running, as the core reports itself.
    public var coreDescription: String { cpu.coreDescription }
    var bus: NeXTBus
    var cpu: Processor

    /// Lifetime KMS words acknowledged by reading pending input data, including across resets.
    public var inputStatistics: (keyboard: Int, mouse: Int) { bus.inputStatistics }
    /// Observes CPU accesses to motherboard register space, never debugger or DMA reads.
    public var registerAccessObserver: ((RegisterAccess) -> Void)? {
        get { bus.registerAccessObserver }
        set { bus.registerAccessObserver = newValue }
    }
    /// Called after interrupt delivery, before each instruction. Return false to stop before it.
    /// Either diagnostic hook selects interpreted single steps, without idle or host shortcuts.
    public var beforeInstruction: ((Processor.Registers, Int) -> Bool)?

    public internal(set) var instructions = 0
    /// Instructions of wait loops passed over without being run.
    public internal(set) var idleInstructions = 0
    /// The same, less those during which a NeXTdimension worked.
    public internal(set) var restInstructions = 0
    public internal(set) var isShuttingDown = false
    /// Whether batches run the guest loops `HostRoutines` knows as host code. The result
    /// is the same either way; off is the reference.
    public var runsHostRoutines = true
    /// Compiled 68040 blocks (M68K `MC68040BlockCache`), when the JIT is on; nil interprets
    /// everything. The result is the same either way. Compiled blocks go straight on into the
    /// next compiled one (M68K `MC68040BlockCache.chaining`). Full RAM layouts also read and
    /// write main memory themselves (`directMemoryAccess`); banked layouts use the bus.
    /// These shortcuts come with the JIT, whatever the efficiency mode.
    public var blocks: MC68040BlockCache? {
        didSet {
            blocks?.chaining = true
            blocks?.directMemoryAccess = bus.ramBanks.isFull
        }
    }
    /// Efficiency mode: the guest's wait loops are passed over as device time where that leaves
    /// it exactly as running them would (DelayLoop.swift). The result is the same either way.
    public var efficient = false
    /// Where the kernel's delay loop was found, once.
    var delayLoopTop: UInt32?
    /// Instructions the delay loop's passes were passed over by, so far.
    public internal(set) var delayInstructionsPassed = 0
    var ssdKernelPatch: SSDKernelPatch?

    private let cdROMID: Int?
    let withBoard: Bool

    var desk = InputDesk()
    var boardPace = DimensionPace()

    // How it runs (RunLoop.swift, WaitLoop.swift).
    var lookout = GuestLookout()
    var waits = WaitLoopFinder()
    var lastLevel = 0
    var forceSingle = false

    // ShutdownWatch.swift
    var trapFourTarget: UInt32?
    var trapFourRefreshAt = 0

    public init(rom: Data, model: CPUModel, machine: MachineType = .cube, turbo: Bool = false,
         screen: ScreenSize = .standard, scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil,
         dimensionScreen: ScreenSize = .standard, floppyDrive: Bool = false, opticalDrive: Bool = false, ramBankMegabytes: [Int]? = nil) throws {
        if !model.fits68040Board { throw MachineError.needs68040 }
        self.model = model
        cdROMID = scsiTargets.filter { $0.value.isRemovable }.keys.min()
        bus = try NeXTBus(rom: rom, model: model, machine: machine, turbo: turbo, screen: screen,
                          scsiTargets: scsiTargets, dimensionROM: dimensionROM, dimensionScreen: dimensionScreen,
                          floppyDrive: floppyDrive, opticalDrive: opticalDrive, ramBankMegabytes: ramBankMegabytes)
        withBoard = bus.dimension != nil
        bus.useCPUClock(inROM: true)
        cpu = Processor(model)
        try cpu.reset(memory: &bus)
    }

    public func reset() throws {
        cpu = Processor(model)
        (instructions, lastLevel) = (0, 0)
        lookout = GuestLookout()
        waits.forget()
        bus.useCPUClock(inROM: true)
        desk.clear()
        boardPace = DimensionPace()
        bus.dimension?.reset()
        bus.dimensionIdle = false
        bus.resetDevices()
        ssdKernelPatch?.reset()
        isShuttingDown = false
        trapFourTarget = nil
        trapFourRefreshAt = 0
        try cpu.reset(memory: &bus)
    }

    static func mouseStep(toward x: Int, _ y: Int) -> (dx: Int, dy: Int, factor: Int) {
        let r = MouseRecord.toward(x, y)
        return (r.dx, r.dy, r.factor)
    }
}

// MARK: Media

extension NeXTMachine {
    public func hasMedia(in drive: Drive) -> Bool? {
        if drive == .floppy { return bus.floppyHasMedia }
        if drive == .optical { return bus.opticalHasMedia }
        guard let id = cdROMID else { return nil }
        return bus[scsiTarget: id]?.hasMedia
    }

    public func insert(_ media: Media?, in drive: Drive) throws {
        if drive == .optical { return bus.insertOptical(media) }
        guard drive == .cdROM else { return try bus.insertFloppy(media) }
        guard let id = cdROMID, var unit = bus[scsiTarget: id] else { return }
        switch media {
        case let disc?: try unit.insert(disc)
        case nil: unit.eject()
        }
        bus[scsiTarget: id] = unit
    }
}
