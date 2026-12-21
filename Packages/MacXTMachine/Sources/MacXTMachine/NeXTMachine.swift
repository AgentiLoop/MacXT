// NeXT machine: CPU and bus, input queueing, media changes, batched run loop with
// idle skipping, NeXTdimension sync and shutdown detection, written from CLEANROOM_SPEC.md (3.8;
// its entries into the guest patches 3.13) only.
// Manual: none; the run loop is MacXT's own. The processor is the M68K package's (MC68040UM);
//   the pace of a NeXTdimension's i860 is the NeXTdimension module's (its CLEANROOM_II.md 5.2).

import EmulatorMedia
import Foundation
import GuestPatches
import GuestScreen
import M68K
import NeXTdimension
import SCSITargetKit

/// True for addresses where the boot ROM answers (its low mirror and its own window).
private func liesInROM(_ pc: UInt32) -> Bool {
    pc < 0x0002_0000 || (0x0100_0000 ..< 0x0102_0000).contains(pc)
}

/// Supervisor bit of the 68k status register.
private let supervisorBit: UInt16 = 0x2000

// MARK: - Mouse records

/// One keyboard/mouse-interface movement record and the multiplier NeXTSTEP applies to it.
struct MouseRecord: Equatable {
    var dx: Int, dy: Int, factor: Int

    /// The size NeXTSTEP uses to pick its acceleration: the sum of the absolute axes.
    static func size(_ a: Int, _ b: Int) -> Int { a + b }

    /// Every small record worth considering, largest acceleration band first.
    static let ladder: [MouseRecord] = [(6, 8), (5, 6), (4, 4), (3, 2), (2, 1), (1, 1)].flatMap { band in
        (0 ... band.0).flatMap { x in
            (0 ... band.0).compactMap { y in size(x, y) == band.0 ? MouseRecord(dx: x, dy: y, factor: band.1) : nil }
        }
    }

    var reach: Int { (dx + dy) * factor }

    func fits(_ width: Int, _ height: Int) -> Bool { dx * factor <= width && dy * factor <= height }

    /// Small records never move either axis more than 48 pixels. Preserve ladder order for ties.
    private static let smallRecords: [MouseRecord] = (0..<49 * 49).map { index in
        ladder.reduce(MouseRecord(dx: 0, dy: 0, factor: 1)) { held, next in
            next.fits(index / 49, index % 49) && next.reach > held.reach ? next : held
        }
    }

    /// The record whose accelerated movement gets furthest toward (x, y) without passing it.
    static func toward(_ x: Int, _ y: Int) -> MouseRecord {
        let width = abs(x), height = abs(y)
        let coarse = MouseRecord(dx: Swift.min(63, width / 10), dy: Swift.min(63, height / 10), factor: 10)
        // A valid coarse record reaches at least 70 pixels; the small ladder reaches at most 64.
        let pick = size(coarse.dx, coarse.dy) >= 7 ? coarse
            : smallRecords[Swift.min(width, 48) * 49 + Swift.min(height, 48)]
        return MouseRecord(dx: pick.dx * x.signum(), dy: pick.dy * y.signum(), factor: pick.factor)
    }
}

// MARK: - Host input waiting for the guest

private struct InputDesk {
    enum Event {
        case press(UInt8, modifiers: UInt8, down: Bool)
        case buttons(left: Bool, right: Bool)
        /// Movement made before the button change that follows it: it lands first.
        case motion(dx: Int, dy: Int)
    }

    private var events: [Event] = []
    private var eventHead = 0
    var driftX = 0, driftY = 0
    /// Movement that must be delivered before any further queued event.
    var owedX = 0, owedY = 0
    var nextMotionAt = 0
    var heldLeft = false, heldRight = false
    var sentLeft = false, sentRight = false

    var hasEvents: Bool { eventHead < events.count }
    var hasOwed: Bool { owedX != 0 || owedY != 0 }
    var hasDrift: Bool { driftX != 0 || driftY != 0 || hasOwed }
    var hasWork: Bool { hasEvents || hasDrift }

    mutating func append(_ event: Event) { events.append(event) }

    mutating func takeEvent() -> Event {
        if events.count == 1 { return events.removeLast() }
        let event = events[eventHead]
        eventHead += 1
        if eventHead == events.count {
            events.removeAll(keepingCapacity: true)
            eventHead = 0
        } else if eventHead >= 1024, eventHead >= events.count - eventHead {
            // Compact only after consuming at least half: amortized constant-time dequeue.
            events.removeFirst(eventHead)
            eventHead = 0
        }
        return event
    }

    mutating func clear() {
        events = []
        eventHead = 0
        driftX = 0; driftY = 0
        owedX = 0; owedY = 0
        nextMotionAt = 0
    }
}

// MARK: - Idle-loop detection bookkeeping

private struct IdleGovernor {
    static let floor = 256, ceiling = 65_536, probeLength = 64

    var quietStreak = 0
    var streakNeeded = IdleGovernor.floor

    var ready: Bool { quietStreak >= streakNeeded }
    var shortfall: Int { streakNeeded - quietStreak }

    mutating func record(clean: Bool, count: Int) { quietStreak = clean ? quietStreak + count : 0 }
    mutating func foundLoop() { streakNeeded = Self.floor }
    mutating func backOff() {
        quietStreak = 0
        streakNeeded = Swift.min(streakNeeded * 2, Self.ceiling)
    }
}

private enum ProbeVerdict { case repeats, inconclusive, working }

// MARK: - The machine

public final class NeXTMachine {
    public enum Drive: Sendable, Hashable, CaseIterable { case cdROM, floppy }

    public let model: CPUModel
    /// The processor core actually running, as the core reports itself.
    public var coreDescription: String { cpu.coreDescription }
    var bus: NeXTBus
    private(set) var cpu: Processor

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

    public private(set) var instructions = 0
    public private(set) var idleInstructions = 0
    public private(set) var restInstructions = 0
    public private(set) var isShuttingDown = false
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
    private let withBoard: Bool

    private var desk = InputDesk()
    private var idle = IdleGovernor()
    private var lastLevel = 0
    private var forceSingle = false

    private var kernelLookAt = 0
    private var kernelWatchUntil = 0
    /// When the screen patches last changed memory in this watch; nil until they have.
    private var kernelChangedAt: Int?
    /// How long the kernel search goes on after it last changed something.
    private static let kernelSettleInstructions = 50_000_000
    private var clockLookAt = 0
    /// When the 68060's name is next looked for in guest memory (ProcessorName.swift).
    private var processorNameLookAt = 0
    private var romSamples = 0

    private var trapFourTarget: UInt32?
    private var trapFourRefreshAt = 0

    private var boardPace = DimensionPace()

    public init(rom: Data, model: CPUModel, machine: MachineType = .cube, turbo: Bool = false,
         screen: ScreenSize = .standard, scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil,
         dimensionScreen: ScreenSize = .standard, floppyDrive: Bool = false, ramBankMegabytes: [Int]? = nil) throws {
        if !model.fits68040Board { throw MachineError.needs68040 }
        self.model = model
        cdROMID = scsiTargets.filter { $0.value.isRemovable }.keys.min()
        bus = try NeXTBus(rom: rom, model: model, machine: machine, turbo: turbo, screen: screen,
                          scsiTargets: scsiTargets, dimensionROM: dimensionROM, dimensionScreen: dimensionScreen,
                          floppyDrive: floppyDrive, ramBankMegabytes: ramBankMegabytes)
        withBoard = bus.dimension != nil
        bus.useCPUClock(inROM: true)
        cpu = Processor(model)
        try cpu.reset(memory: &bus)
    }

    public func reset() throws {
        cpu = Processor(model)
        (instructions, kernelLookAt, kernelWatchUntil, lastLevel) = (0, 0, 0, 0)
        kernelChangedAt = nil
        clockLookAt = 0
        processorNameLookAt = 0
        romSamples = 0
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

// MARK: Input

extension NeXTMachine {
    public func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool) {
        desk.append(.press(keycode, modifiers: modifiers, down: down))
    }

    public func mouseMove(dx: Int, dy: Int) {
        desk.driftX += dx
        desk.driftY += dy
    }

    /// Moves the pointer by `dx`, `dy` in full, apart from any motion before or after it:
    /// a move far past the screen's edge stops there, so this puts the pointer into a corner
    /// (motion merely added up would let a later move back cancel part of it).
    public func mouseMoveAlone(dx: Int, dy: Int) {
        queuePendingMotion()
        desk.append(.motion(dx: dx, dy: dy))
    }
    /// Queues the motion added up so far, so that it lands before what is queued next.
    private func queuePendingMotion() {
        guard desk.driftX != 0 || desk.driftY != 0 else { return }
        desk.append(.motion(dx: desk.driftX, dy: desk.driftY))
        (desk.driftX, desk.driftY) = (0, 0)
    }
    public func mouseButton(left: Bool, down: Bool) {
        // The click lands where the pointer was moved to before it, not where it still is.
        queuePendingMotion()
        if left { desk.heldLeft = down } else { desk.heldRight = down }
        desk.append(.buttons(left: desk.heldLeft, right: desk.heldRight))
    }

    private func handOverInput() throws {
        // Movement that is not due yet is the usual case while the pointer moves, and it
        // is settled without asking the bus (which costs a copy of the bus).
        if !desk.hasEvents, instructions < desk.nextMotionAt { return }
        if bus.kmsRecordPending { return }
        if desk.hasOwed {
            if instructions < desk.nextMotionAt { return }
            desk.nextMotionAt = instructions + bus.instructions(forMicroseconds: 16_000)
            let record = MouseRecord.toward(desk.owedX, desk.owedY)
            desk.owedX -= record.dx * record.factor
            desk.owedY -= record.dy * record.factor
            bus.mouse(dx: record.dx, dy: record.dy, left: desk.sentLeft, right: desk.sentRight)
            return
        }
        if desk.hasEvents {
            switch desk.takeEvent() {
            case let .press(code, modifiers, down):
                try bus.key(code, modifiers: modifiers, down: down)
            case let .buttons(left, right):
                (desk.sentLeft, desk.sentRight) = (left, right)
                bus.mouse(dx: 0, dy: 0, left: left, right: right)
            case let .motion(dx, dy):
                (desk.owedX, desk.owedY) = (dx, dy)
                return try handOverInput()
            }
            return
        }
        if instructions < desk.nextMotionAt || (desk.driftX == 0 && desk.driftY == 0) { return }
        desk.nextMotionAt = instructions + bus.instructions(forMicroseconds: 16_000)
        let record = MouseRecord.toward(desk.driftX, desk.driftY)
        desk.driftX -= record.dx * record.factor
        desk.driftY -= record.dy * record.factor
        bus.mouse(dx: record.dx, dy: record.dy, left: desk.sentLeft, right: desk.sentRight)
    }
}

// MARK: Media

extension NeXTMachine {
    public func hasMedia(in drive: Drive) -> Bool? {
        if drive == .floppy { return bus.floppyHasMedia }
        guard let id = cdROMID else { return nil }
        return bus[scsiTarget: id]?.hasMedia
    }

    public func insert(_ media: Media?, in drive: Drive) throws {
        guard drive == .cdROM else { return try bus.insertFloppy(media) }
        guard let id = cdROMID, var unit = bus[scsiTarget: id] else { return }
        switch media {
        case let disc?: try unit.insert(disc)
        case nil: unit.eject()
        }
        bus[scsiTarget: id] = unit
    }
}

// MARK: Shutdown watch

extension NeXTMachine {
    private func physicalLong(_ address: UInt32) -> UInt32? {
        let offset = Int(address &- NeXTBus.ramBase)
        if let at = bus.ramBanks.index(offset: offset, count: 4) {
            return bus.ram[at ..< at + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        }
        guard offset < bus.ramBanks.addressBytes - 3 else { return nil }
        var value: UInt32 = 0
        for lane in 0..<4 {
            guard let at = bus.ramBanks.index(offset: offset + lane) else { return nil }
            value = value << 8 | UInt32(bus.ram[at])
        }
        return value
    }

    /// Walks the 68040 user tables (root, pointer, page; 4 or 8 KiB pages) to read a long.
    private func virtualLong(_ address: UInt32, on core: MC68040) -> UInt32? {
        let tc = core.translationControlRegister
        if tc & 0x8000 == 0 { return physicalLong(address) }
        let bigPages = tc & 0x4000 != 0
        let offsetMask: UInt32 = bigPages ? 0x1FFF : 0x0FFF
        let tableMask: UInt32 = bigPages ? 0xFFFF_FF80 : 0xFFFF_FF00
        let pageIndex = bigPages ? address >> 13 & 0x1F : address >> 12 & 0x3F

        func valid(_ d: UInt32?) -> UInt32? { d.flatMap { $0 & 2 != 0 ? $0 : nil } }
        guard let root = valid(physicalLong((core.userRootPointer & 0xFFFF_FE00) + (address >> 25) * 4)),
              let table = valid(physicalLong((root & 0xFFFF_FE00) + (address >> 18 & 0x7F) * 4)),
              var leaf = physicalLong((table & tableMask) + pageIndex * 4) else { return nil }
        if leaf & 3 == 2 { leaf = physicalLong(leaf & ~3) ?? 0 }
        if leaf & 1 == 0 { return nil }
        return physicalLong(leaf & ~offsetMask | address & offsetMask)
    }

    private func observeTrap(at pc: UInt32) {
        if instructions >= trapFourRefreshAt {
            trapFourRefreshAt = instructions + 4096
            trapFourTarget = physicalLong(cpu.m68040.vectorBaseRegister &+ 4 * 36)
        }
        let interesting = isShuttingDown ? liesInROM(pc) : pc == trapFourTarget
        guard interesting, cpu.m68040.statusRegister & supervisorBit != 0 else { return }
        if isShuttingDown {
            isShuttingDown = false
            return
        }
        let core = cpu.m68040
        switch core[data: 0] {
        case 55:
            isShuttingDown = true
        case 37:
            let words = [4, 8, 12].map { virtualLong(core.userStackPointer &+ UInt32($0), on: core) }
            isShuttingDown = (words[0], words[1]) == (1, 18) || (words[1], words[2]) == (1, 18)
        default:
            break
        }
    }
}

// MARK: NeXTdimension

extension NeXTMachine {
    /// The i860 runs up to the host's instruction count; how far is the board's module's
    /// (NeXTdimension's `DimensionPace`).
    private func catchUpBoard() throws {
        guard let board = bus.dimension else { return }
        do {
            if let rest = try boardPace.catchUp(board, to: instructions, cyclesPerInstruction: NeXTBus.clocksPerInstruction,
                                                clockMHz: bus.baseCPUFrequencyMHz) {
                restInstructions += rest
                bus.dimensionIdle = board.idle
            }
        } catch is DimensionUnfit {
            throw MachineError.dimensionScreenUnsupported
        }
        bus.syncSlotInterrupt()
    }

    private var boardBatchCap: Int {
        DimensionPace.batchCap(bus.dimension, idle: bus.dimensionIdle, cyclesPerInstruction: NeXTBus.clocksPerInstruction,
                               clockMHz: bus.baseCPUFrequencyMHz)
    }
}

// MARK: Running

extension NeXTMachine {
    private func raise(_ level: Int) throws {
        if level != 0, !(level == 7 && lastLevel == 7) {
            _ = try cpu.interrupt(level: level, memory: &bus)
        }
        lastLevel = level
    }

    private func watchForKernel() throws {
        if ssdKernelPatch?.installed == false {
            try ssdKernelPatch?.installIfReady(pc: cpu.programCounter,
                supervisor: cpu.m68040.statusRegister & supervisorBit != 0, bus: &bus)
        }
        if instructions >= clockLookAt {
            clockLookAt = instructions + 1_000_000
            // Checked throughout, not once: a reboot keeps the old kernel's values in RAM
            // until the new kernel stores the real board's speed again.
            bus.reportBoardClock()
            // The MC68060 core: the guest's 68040 names become 68060. All of RAM is searched
            // (shared library pages lie anywhere), so less often than the clock.
            if model == .m68060, instructions >= processorNameLookAt {
                // Until found, every 100 million instructions; once found, every 20 million. Only
                // the pages stored to since the last search are searched again.
                processorNameLookAt = instructions + (bus.processorNameDigits.isEmpty ? 100_000_000 : 20_000_000)
                bus.reportMC68060Name()
            }
            // The ROM runs at its board's clock (its self test needs it), everything after
            // at the full clock. Two samples in a row in ROM mean the guest rebooted.
            // User programs also run at low addresses: only supervisor code there is the ROM.
            let inROM = liesInROM(cpu.programCounter) && cpu.m68040.statusRegister & supervisorBit != 0
            romSamples = inROM ? romSamples + 1 : 0
            if romSamples == 0 { bus.useCPUClock(inROM: false) }
            else if romSamples >= 2 { bus.useCPUClock(inROM: true) }
        }
        guard bus.screen != .standard, instructions >= kernelLookAt else { return }
        kernelLookAt = instructions + 1_000_000
        if liesInROM(cpu.programCounter), cpu.registerSnapshot.status & supervisorBit != 0 {
            kernelWatchUntil = instructions + 500_000_000
            kernelChangedAt = nil
        }
        // Once the kernel has been given the screen, the search is soon over: the kernel's
        // description is set up early, and a reboot goes through the ROM, which starts it again.
        if instructions < kernelWatchUntil, kernelChangedAt.map({ instructions < $0 + Self.kernelSettleInstructions }) ?? true,
           bus.extendKernelVideoMemory() {
            kernelChangedAt = instructions
        }
    }

    private func batchLength(_ remaining: Int, skipping: Bool) -> Int {
        if forceSingle || beforeInstruction != nil || bus.registerAccessObserver != nil { return 1 }
        // A running minimum: this is asked before every batch, so no array is built.
        var length = Swift.min(remaining, bus.quietInstructionCount() + 1)
        if withBoard { length = Swift.min(length, boardBatchCap) }
        if desk.hasDrift { length = Swift.min(length, Swift.max(1, desk.nextMotionAt - instructions)) }
        if skipping, !idle.ready { length = Swift.min(length, idle.shortfall) }
        return length
    }

    public func run(instructions limit: Int, skippingIdle: Bool = false) throws {
        var left = Swift.max(0, limit)
        while left > 0 {
            try watchForKernel()
            let writesBefore = bus.memoryWrites
            let sideEffectFreeReadsBefore = bus.sideEffectFreeDeviceReads
            if desk.hasWork { try handOverInput() }
            if withBoard, boardPace.isDue(at: instructions) { try catchUpBoard() }
            try raise(bus.pendingInterruptLevel())
            if cpu.isStopped { break }
            if let beforeInstruction, !beforeInstruction(cpu.registerSnapshot, instructions) { break }

            let length = batchLength(left, skipping: skippingIdle)
            if length == 1 {
                bus.needsAttention = false
                let pc = try diagnosticStep()
                instructions += 1
                observeTrap(at: pc)
                try bus.tick()
                left -= 1
                forceSingle = bus.needsAttention
                idle.record(clean: !forceSingle && bus.memoryWrites == writesBefore
                                && bus.sideEffectFreeDeviceReads == sideEffectFreeReadsBefore, count: 1)
            } else if skippingIdle, idle.ready {
                left -= try passOverIdle(within: length)
            } else if efficient, case let passed = try passOverDelayLoop(within: length), passed > 0 {
                left -= passed
                forceSingle = bus.needsAttention
            } else {
                let done = try executeBatch(length)
                left -= done
                // A batch that polled a register read without side effects ran on, but it touched a
                // device all the same: as when such a read ended it, it is not idle time.
                let tidy = done == length && !forceSingle && !bus.needsAttention && bus.memoryWrites == writesBefore
                    && bus.sideEffectFreeDeviceReads == sideEffectFreeReadsBefore
                idle.record(clean: tidy, count: done)
            }
        }
        if withBoard { try catchUpBoard() }
    }

    private func diagnosticStep() throws -> UInt32 {
        if bus.registerAccessObserver != nil {
            bus.registerAccessContext = (cpu.programCounter, instructions)
        }
        defer { bus.registerAccessContext = nil }
        return try cpu.step(memory: &bus)
    }

    /// Probes for an idle loop inside a batch of `length`; returns instructions consumed.
    private func passOverIdle(within length: Int) throws -> Int {
        let window = Swift.min(length, IdleGovernor.probeLength)
        let (ran, verdict) = try probe(upTo: window)
        switch verdict {
        case .repeats:
            idle.foundLoop()
            let skip = length - ran
            try passOverAsRest(skip)
            idleInstructions += skip
            return ran + skip
        case .inconclusive where window < IdleGovernor.probeLength:
            return ran
        default:
            idle.backOff()
            return ran
        }
    }

    /// `count` instructions passed over: device time moves on, the processor does not run.
    func passOverAsRest(_ count: Int) throws {
        try bus.advance(instructions: count)
        instructions += count
        if withBoard { boardPace.passedOver(count) } else { restInstructions += count }
    }

    private func probe(upTo window: Int) throws -> (Int, ProbeVerdict) {
        let origin = cpu.m68040
        let startedAt = origin.programCounter
        let writes = bus.memoryWrites
        let sideEffectFreeReadsAtStart = bus.sideEffectFreeDeviceReads
        let modeBits: UInt16 = 0x2700
        var count = 0
        while count < window {
            let step = try executeBatch(1)
            count += step
            let calm = step == 1 && !bus.needsAttention && bus.memoryWrites == writes
                && bus.sideEffectFreeDeviceReads == sideEffectFreeReadsAtStart
                && cpu.m68040.statusRegister & modeBits == origin.statusRegister & modeBits
            if !calm { return (count, .working) }
            // Only back where it started can the processor be as it was: the whole state is
            // compared then, not after every instruction.
            if cpu.programCounter == startedAt, cpu.m68040 == origin { return (count, .repeats) }
        }
        return (count, .inconclusive)
    }

    func executeBatch(_ count: Int) throws -> Int {
        var executed = 0
        var pending: (any Error)?
        bus.needsAttention = false
        bus.deviceTimeExact = false
        do {
            try cpu.run(memory: &bus, instructions: count, executed: &executed, routines: runsHostRoutines, blocks: blocks)
        } catch {
            pending = error
        }
        bus.deviceTimeExact = true
        instructions += executed
        observeTrap(at: cpu.programCounter)
        try bus.catchUp(instructions: executed)
        if let pending { throw pending }
        return executed
    }

    /// Reference loop: input, board sync, interrupt, one step and one tick per instruction.
    func runStepwise(instructions limit: Int) throws {
        var n = 0
        while n < limit {
            try watchForKernel()
            if desk.hasWork { try handOverInput() }
            if withBoard { try catchUpBoard() }
            try raise(bus.interruptLevel)
            if cpu.isStopped { break }
            _ = try cpu.step(memory: &bus)
            instructions += 1
            try bus.tick()
            n += 1
        }
        if withBoard { try catchUpBoard() }
    }
}
