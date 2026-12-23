// How the machine runs: batches of instructions between the devices' deadlines, with what has
// to be looked after between two of them, and the one-instruction-at-a-time loop that says what
// the outcome must be. From CLEANROOM_SPEC.md 3.8.4 and 3.8.5.
// Manual: none; the run loop is MacXT's own. The pace of a NeXTdimension's i860 is the
//   NeXTdimension module's (its CLEANROOM_SPEC.md 3.15).

import GuestPatches
import M68K
import NeXTdimension

/// True for addresses where the boot ROM answers (its low mirror and its own window).
func liesInROM(_ pc: UInt32) -> Bool {
    pc < 0x0002_0000 || (0x0100_0000 ..< 0x0102_0000).contains(pc)
}

/// Supervisor bit of the 68k status register.
let supervisorBit: UInt16 = 0x2000

/// When the running guest is next looked at from outside, in instructions.
struct GuestLookout {
    /// The kernel's idea of the board's clock, and whether the ROM runs.
    var clockAt = 0
    /// Looks in a row that found the processor in the ROM.
    var romSamples = 0
    /// The 68060's name in guest memory (ProcessorName.swift).
    var processorNameAt = 0
    /// The kernel's description of a larger screen, looked for until some time after a start.
    var kernelAt = 0
    var kernelWatchUntil = 0
    /// When the screen patches last changed memory in this watch; nil until they have.
    var kernelChangedAt: Int?

    static let interval = 1_000_000
    static let kernelWatch = 500_000_000
    /// How long the kernel search goes on after it last changed something.
    static let kernelSettle = 50_000_000
    /// The names are looked for in all of RAM: seldom until found, more often then, when only
    /// the pages stored to since are searched again.
    static let nameSearch = 100_000_000, nameSearchOnceFound = 20_000_000
}

// MARK: - Looking at the guest

extension NeXTMachine {
    private var inROM: Bool { liesInROM(cpu.programCounter) && cpu.m68040.statusRegister & supervisorBit != 0 }

    private func lookAtGuest() throws {
        if ssdKernelPatch?.installed == false {
            try ssdKernelPatch?.installIfReady(pc: cpu.programCounter,
                supervisor: cpu.m68040.statusRegister & supervisorBit != 0, bus: &bus)
        }
        if instructions >= lookout.clockAt { lookAtClock() }
        if bus.screen != .standard, instructions >= lookout.kernelAt { lookAtKernelScreen() }
    }

    private func lookAtClock() {
        lookout.clockAt = instructions + GuestLookout.interval
        // Checked throughout, not once: a reboot keeps the old kernel's values in RAM
        // until the new kernel stores the real board's speed again.
        bus.reportBoardClock()
        if model == .m68060, instructions >= lookout.processorNameAt {
            lookout.processorNameAt = instructions
                + (bus.processorNameDigits.isEmpty ? GuestLookout.nameSearch : GuestLookout.nameSearchOnceFound)
            bus.reportMC68060Name()
        }
        // The ROM runs at its board's clock (its self test needs it), everything after at the
        // full clock. Two looks in a row in the ROM mean the guest rebooted. (User programs also
        // run at low addresses: only supervisor code there is the ROM.)
        lookout.romSamples = inROM ? lookout.romSamples + 1 : 0
        if lookout.romSamples != 1 { bus.useCPUClock(inROM: lookout.romSamples > 1) }
    }

    /// Once the kernel has been given the screen, the search is soon over: the kernel's
    /// description is set up early, and a reboot goes through the ROM, which starts it again.
    private func lookAtKernelScreen() {
        lookout.kernelAt = instructions + GuestLookout.interval
        if inROM {
            lookout.kernelWatchUntil = instructions + GuestLookout.kernelWatch
            lookout.kernelChangedAt = nil
        }
        let settled = lookout.kernelChangedAt.map { instructions >= $0 + GuestLookout.kernelSettle } ?? false
        if instructions < lookout.kernelWatchUntil, !settled, bus.extendKernelVideoMemory() {
            lookout.kernelChangedAt = instructions
        }
    }
}

// MARK: - NeXTdimension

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

// MARK: - Running

extension NeXTMachine {
    /// Runs `limit` instructions, or up to a STOP. `skippingIdle` passes over the guest's wait
    /// loops without running them; the machine ends up the same.
    public func run(instructions limit: Int, skippingIdle: Bool = false) throws {
        var left = Swift.max(0, limit)
        while left > 0 {
            try lookAtGuest()
            if desk.hasWork { try handOverInput() }
            if withBoard, boardPace.isDue(at: instructions) { try catchUpBoard() }
            try raise(bus.pendingInterruptLevel())
            if cpu.isStopped { break }
            if let beforeInstruction, !beforeInstruction(cpu.registerSnapshot, instructions) { break }

            let length = batchLength(left)
            if skippingIdle, !diagnosing, try passOverWaitLoop(length) {
                left -= length
            } else if length == 1 {
                try runOne()
                left -= 1
            } else if skippingIdle, waits.isLikely(at: cpu.programCounter) {
                left -= try lookForWaitLoop(within: length)
            } else if efficient, case let passed = try passOverDelayLoop(within: length), passed > 0 {
                left -= passed
                forceSingle = bus.needsAttention
            } else {
                left -= try runWatched(skippingIdle ? Swift.min(length, waits.shortfall) : length)
            }
        }
        if withBoard { try catchUpBoard() }
    }

    /// The reference: input, board, interrupt, one step and one tick for every instruction.
    func runStepwise(instructions limit: Int) throws {
        waits.forget()
        var n = 0
        while n < limit {
            try lookAtGuest()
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

    private func raise(_ level: Int) throws {
        if level != 0, !(level == 7 && lastLevel == 7), try cpu.interrupt(level: level, memory: &bus) {
            waits.forget()
        }
        lastLevel = level
    }

    private var diagnosing: Bool { beforeInstruction != nil || bus.registerAccessObserver != nil }

    /// Up to and with the instruction in whose time a device is next due, or something else is.
    private func batchLength(_ remaining: Int) -> Int {
        if forceSingle || diagnosing { return 1 }
        var length = Swift.min(remaining, bus.quietInstructionCount() + 1)
        if withBoard { length = Swift.min(length, boardBatchCap) }
        if desk.hasDrift { length = Swift.min(length, Swift.max(1, desk.nextMotionAt - instructions)) }
        return length
    }

    /// One instruction with its own tick. After one that touched a device the next is run so too.
    private func runOne() throws {
        waits.forget()
        let before = bus.changes
        bus.needsAttention = false
        let pc = try diagnosticStep()
        instructions += 1
        observeTrap(at: pc)
        try bus.tick()
        forceSingle = bus.needsAttention
        waits.ran(1, calmly: !forceSingle && bus.changes.madeNoAccess(since: before))
    }

    private func diagnosticStep() throws -> UInt32 {
        if bus.registerAccessObserver != nil {
            bus.registerAccessContext = (cpu.programCounter, instructions)
        }
        defer { bus.registerAccessContext = nil }
        return try cpu.step(memory: &bus)
    }

    /// A batch, and whether the guest did nothing in it but think: a stretch of such batches
    /// makes a wait loop likely.
    private func runWatched(_ length: Int) throws -> Int {
        let before = bus.changes
        let done = try executeBatch(length)
        waits.ran(done, calmly: done == length && !bus.needsAttention && bus.changes.madeNoAccess(since: before))
        return done
    }

    /// Up to `count` instructions ahead of device time, which is then brought up to them. Ends
    /// early after a device access.
    func executeBatch(_ count: Int) throws -> Int {
        waits.forget()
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

    /// `count` instructions passed over: device time moves on, the processor does not run.
    func passOverAsRest(_ count: Int) throws {
        try bus.advance(instructions: count)
        instructions += count
        if withBoard { boardPace.passedOver(count) } else { restInstructions += count }
    }
}
