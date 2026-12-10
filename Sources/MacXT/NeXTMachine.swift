import Foundation
import M68K


/// Virtual CPU and memory throughput relative to the existing instruction-time model,
/// not a claim about physical bus cycles. Peripheral clocks keep their original rate.
enum MachineSpeed: Int, CaseIterable, Sendable {
    case normal = 1, double = 2, quadruple = 4

    var deviceClocksPerInstruction: Int { NeXTBus.clocksPerInstruction / rawValue }
    var nanosecondsPerInstruction: Int { deviceClocksPerInstruction * 1000 / NeXTBus.clocksPerMicrosecond }
}

/// The board a 68040 runs on; the other CPUs always use the cube's monochrome board.
/// The four 68040 boards offered here are the cube and the colour station, each standard
/// or turbo. The turbo boards need a turbo ROM (Rev 3.x). There is no color cube: a cube
/// gets color from a NeXTdimension board in a NextBus slot (`NeXTBus.dimension`).
enum MachineType: String, CaseIterable, Identifiable {
    case cube = "NeXTcube", colorStation = "NeXTstation Color"
    case cubeTurbo = "NeXTcube Turbo", colorStationTurbo = "NeXTstation Turbo Color"
    var id: String { rawValue }
    var isColor: Bool { self == .colorStation || self == .colorStationTurbo }
    var isTurbo: Bool { self == .cubeTurbo || self == .colorStationTurbo }

    init(color: Bool, turbo: Bool) {
        self = color ? (turbo ? .colorStationTurbo : .colorStation) : (turbo ? .cubeTurbo : .cube)
    }
}

/// A guest bus error (/BERR or /TEA); the CPU library takes the bus-error exception.
struct NeXTBusError: M68KAccessFault, Equatable {
    let address: UInt32
    let write: Bool
    var faultAddress: UInt32 { address }
    var faultIsWrite: Bool { write }
}

enum MachineError: Error, CustomStringConvertible {
    case invalidROM(Int)
    case needs68040
    case screenUnsupported
    case needsCube
    case dimensionScreenUnsupported
    case unmapped(UInt32, write: Bool)
    case readOnly(UInt32)

    var description: String {
        switch self {
        case .invalidROM(let size): return "Expected a 64 or 128 KiB ROM; received \(size) bytes."
        case .needs68040: return "MacXT supports only 68040 machines."
        case .screenUnsupported: return "Another screen size needs a 68040 and a ROM that describes the screen as Rev 2.5 v66 and Rev 3.3 v74 do."
        case .needsCube: return "A NeXTdimension board needs a NeXTcube with a 68040."
        case .dimensionScreenUnsupported:
            return "The NeXTdimension board's software is not NeXTSTEP 3.3's: another screen size cannot be given to it."
        case .unmapped(let address, let write):
            return String(format: "Unimplemented %@ at $%08X", write ? "write" : "read", address)
        case .readOnly(let address): return String(format: "ROM write at $%08X", address)
        }
    }
}


final class NeXTMachine {
    let model: CPUModel
    var bus: NeXTBus
    private(set) var cpu: Processor
    private(set) var instructions = 0
    private var previousInterruptLevel = 0

    // Host input waiting for the guest. The keyboard/mouse interface holds one record at
    // a time, so key and button changes queue up and pointer movement accumulates; `run`
    // hands over the next one as soon as the guest has read the last.
    private enum Input {
        case key(UInt8, modifiers: UInt8, down: Bool)
        case buttons(left: Bool, right: Bool)
    }
    private var inputQueue: [Input] = []
    private var motion = (dx: 0, dy: 0)
    // Movement goes out as one record per 16 ms of guest time, like a polled mouse.
    private var motionDue = 0
    private var buttons = (left: false, right: false)
    private var deliveredButtons = (left: false, right: false)

    /// Queues a key press or release; `keycode` and `modifiers` are as for `NeXTBus.key`.
    func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool) {
        inputQueue.append(.key(keycode, modifiers: modifiers, down: down))
    }

    /// Adds pointer movement in guest pixels, right and down positive.
    func mouseMove(dx: Int, dy: Int) {
        motion.dx += dx
        motion.dy += dy
    }

    /// Queues a press or release of the left or right mouse button.
    func mouseButton(left: Bool, down: Bool) {
        if left { buttons.left = down } else { buttons.right = down }
        inputQueue.append(.buttons(left: buttons.left, right: buttons.right))
    }

    /// NeXTSTEP 3.3 multiplies each mouse record by a factor chosen from its size (the
    /// larger axis plus half the smaller): measured here with its default settings as
    /// 1 up to size 2, then 2, 4, 6, 8 for sizes 3 to 6 and 10 from 7 up. To move the
    /// guest's pointer by the pixels the host asked for, this picks the largest record
    /// whose multiplied movement does not overshoot, and what factor the guest applies.
    private static let mouseSteps: [(dx: Int, dy: Int, factor: Int)] = {
        var steps: [(dx: Int, dy: Int, factor: Int)] = []
        for (limit, factor) in [(6, 8), (5, 6), (4, 4), (3, 2), (2, 1), (1, 1)] {
            for dx in 0...limit {
                for dy in 0...limit where max(dx, dy) + min(dx, dy) / 2 == limit {
                    steps.append((dx, dy, factor))
                }
            }
        }
        return steps
    }()

    static func mouseStep(toward x: Int, _ y: Int) -> (dx: Int, dy: Int, factor: Int) {
        let xMagnitude = abs(x), yMagnitude = abs(y)
        var best = (dx: 0, dy: 0, factor: 1)
        // Sizes of 7 and more are multiplied by 10.
        let far = (dx: min(63, xMagnitude / 10), dy: min(63, yMagnitude / 10))
        if max(far.dx, far.dy) + min(far.dx, far.dy) / 2 >= 7 { best = (far.dx, far.dy, 10) }
        // Keep the original candidate order so ties select the same record.
        for step in mouseSteps where step.dx * step.factor <= xMagnitude
            && step.dy * step.factor <= yMagnitude
            && (step.dx + step.dy) * step.factor > (best.dx + best.dy) * best.factor {
            best = step
        }
        return (best.dx * x.signum(), best.dy * y.signum(), best.factor)
    }

    private func deliverInput() throws {
        guard !bus.keyboardMouseRecordPending else { return }
        if !inputQueue.isEmpty {
            switch inputQueue.removeFirst() {
            case .key(let keycode, let modifiers, let down):
                try bus.key(keycode, modifiers: modifiers, down: down)
            case .buttons(let left, let right):
                deliveredButtons = (left, right)
                bus.mouse(dx: 0, dy: 0, left: left, right: right)
            }
        } else {
            guard instructions >= motionDue else { return }
            motionDue = instructions + bus.instructions(forMicroseconds: 16_000)
            let (dx, dy, factor) = Self.mouseStep(toward: motion.dx, motion.dy)
            motion.dx -= dx * factor
            motion.dy -= dy * factor
            bus.mouse(dx: dx, dy: dy, left: deliveredButtons.left, right: deliveredButtons.right)
        }
    }

    /// A drive whose medium can be changed while the machine runs.
    enum Drive: Sendable, Hashable, CaseIterable { case cdROM, floppy }

    // The SCSI ID of the CD-ROM drive, if the machine has one.
    private let cdROMID: Int?

    /// Whether `drive` holds a medium; nil when the machine has no such drive.
    func hasMedia(in drive: Drive) -> Bool? {
        switch drive {
        case .cdROM: cdROMID.flatMap { bus[scsiTarget: $0]?.hasMedia }
        case .floppy: bus.floppyHasMedia
        }
    }

    /// Puts `media` in `drive` in place of what is there, or with nil takes that out.
    func insert(_ media: Media?, in drive: Drive) throws {
        switch drive {
        case .cdROM:
            guard let cdROMID, var target = bus[scsiTarget: cdROMID] else { return }
            if let media { try target.insert(media) } else { target.eject() }
            bus[scsiTarget: cdROMID] = target
        case .floppy: try bus.insertFloppy(media)
        }
    }

    init(rom: Data, model: CPUModel, machine: MachineType = .cube, turbo: Bool = false,
         screen: ScreenSize = .standard, scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil,
         dimensionScreen: ScreenSize = .standard, floppyDrive: Bool = false, speed: MachineSpeed = .normal) throws {
        guard model == .m68040 else { throw MachineError.needs68040 }
        self.model = model
        cdROMID = scsiTargets.keys.sorted().first { scsiTargets[$0]?.isRemovable == true }
        bus = try NeXTBus(rom: rom, model: model, machine: machine, turbo: turbo, screen: screen,
                          scsiTargets: scsiTargets, dimensionROM: dimensionROM, dimensionScreen: dimensionScreen,
                          floppyDrive: floppyDrive, speed: speed)
        hasDimension = bus.dimension != nil
        cpu = Processor(model)
        try cpu.reset(memory: &bus)
    }

    func reset() throws {
        cpu = Processor(model)
        instructions = 0
        kernelCheckDue = 0
        kernelChecksEnd = 0
        previousInterruptLevel = 0
        inputQueue.removeAll()
        motion = (0, 0)
        motionDue = 0
        dimensionSynced = 0
        dimensionNanosecondRemainder = 0
        skippedSinceSync = 0
        bus.dimension?.reset()
        bus.dimensionIdle = false
        bus.resetDevices()
        isShuttingDown = false
        systemCallHandler = nil
        handlerLookupDue = 0
        try cpu.reset(memory: &bus)
    }

    /// True from when the guest's system starts to shut down until the machine is off or
    /// its ROM runs again, to restart it or as the ROM monitor. The guest shows nothing of
    /// it: measured with NeXTSTEP 3.3 on a NeXTstation Turbo Color, Power Off in the
    /// Workspace left an empty screen for 115 million instructions, 18 seconds, before
    /// the clock chip was told to cut the power. A system that restarts shuts down too.
    private(set) var isShuttingDown = false

    /// Looks whether a 68040 has just trapped for one of the two system calls a shutdown
    /// is made of. A system call of NeXT's kernel is TRAP #4 with its number in D0 and
    /// its arguments on the user stack, and a trap from user mode ends the batch of
    /// instructions it is in, so the processor then stands at the trap's handler.
    /// - 37, kill, of process 1 with SIGTSTP (18): what shuts the system down stops init
    ///   first. In that measurement it came 9 million instructions, 1.5 seconds, after
    ///   the click, and logging out made no such call.
    /// - 55, reboot: the kernel is asked to halt or restart, there 45 million
    ///   instructions, 7 seconds, before the power went.
    private func watchShutdown(pc: UInt32) {
        if instructions >= handlerLookupDue {
            handlerLookupDue = instructions + Self.handlerLookupInterval
            if model == .m68040 { systemCallHandler = ramLong(at: cpu.m68040.vectorBaseRegister &+ 36 * 4) }
        }
        // Nearly every batch ends here, at the cost of one comparison.
        if isShuttingDown {
            guard pc < 0x0002_0000 || (0x0100_0000..<0x0102_0000).contains(pc) else { return }
        } else if pc != systemCallHandler {
            return
        }
        guard model == .m68040, cpu.m68040.statusRegister & 0x2000 != 0 else { return }
        if isShuttingDown {
            isShuttingDown = false
            return
        }
        switch cpu.m68040[data: 0] {
        case 55: isShuttingDown = true
        case 37:
            // The arguments follow the return address. NeXTSTEP 3.3's kill has a saved
            // register on the stack before that.
            let processor = cpu.m68040
            let stack = (1...3).map { userLong(at: processor.userStackPointer &+ UInt32($0 * 4), of: processor) }
            isShuttingDown = stack[0] == 1 && stack[1] == 18 || stack[1] == 1 && stack[2] == 18
        default: break
        }
    }

    // Where TRAP #4 leads, in RAM, where a kernel has its vectors. A kernel sets them once
    // as it starts, so the handler is looked up only every so many instructions.
    private var systemCallHandler: UInt32?
    private var handlerLookupDue = 0
    private static let handlerLookupInterval = 4096

    /// The long at a physical address, if it lies in RAM.
    private func ramLong(at address: UInt32) -> UInt32? {
        let offset = Int(address &- NeXTBus.ramBase)
        guard offset < bus.ram.count - 3 else { return nil }
        return UInt32(bus.ram[offset]) << 24 | UInt32(bus.ram[offset + 1]) << 16
            | UInt32(bus.ram[offset + 2]) << 8 | UInt32(bus.ram[offset + 3])
    }

    /// The long at an address of the user address space, if a page of RAM is mapped
    /// there: the 68040's three levels of tables from the user root pointer, with pages
    /// of 8 KiB or 4 KiB, or the address itself while translation is off.
    private func userLong(at address: UInt32, of cpu: MC68040) -> UInt32? {
        let control = cpu.translationControlRegister
        guard control & 0x8000 != 0 else { return ramLong(at: address) }
        let large = control & 0x4000 != 0
        guard let root = ramLong(at: (cpu.userRootPointer & 0xFFFF_FE00) + (address >> 25) * 4), root & 2 != 0,
              let pointer = ramLong(at: (root & 0xFFFF_FE00) + (address >> 18 & 0x7F) * 4), pointer & 2 != 0,
              var page = ramLong(at: (pointer & (large ? 0xFFFF_FF80 : 0xFFFF_FF00))
                                 + (large ? address >> 13 & 0x1F : address >> 12 & 0x3F) * 4)
        else { return nil }
        if page & 3 == 2 { page = ramLong(at: page & ~3) ?? 0 } // an indirect descriptor
        guard page & 1 != 0 else { return nil }
        let offset: UInt32 = large ? 0x1FFF : 0x0FFF
        return ramLong(at: page & ~offset | address & offset)
    }

    // A NeXTdimension board runs its i860 for the time each batch of 68k instructions
    // took, so the batches are kept short: this many instructions, 82 µs of machine time.
    private let hasDimension: Bool
    private var dimensionNanosecondRemainder = 0
    private var dimensionSynced = 0
    private static let dimensionBatch = 512
    // The fewest host instructions between two catch-ups while the host single-steps:
    // 32 instructions are about a microsecond of a 33 MHz machine's time.
    private static let dimensionMinimumSync = 32
    // Instructions of an idle loop passed over since the board last caught up.
    private var skippedSinceSync = 0

    /// Lets the board catch up with the instructions run since the last call, and its
    /// interrupt request reach the host.
    private func syncDimension() throws {
        let elapsed = instructions - dimensionSynced
        if elapsed > 0 {
            let numerator = elapsed * bus.speed.deviceClocksPerInstruction * 1000 + dimensionNanosecondRemainder
            let nanoseconds = numerator / bus.baseCPUFrequencyMHz
            dimensionNanosecondRemainder = numerator % bus.baseCPUFrequencyMHz
            guard let worked = bus.dimension?.advance(nanoseconds: nanoseconds) else { return }
            if bus.dimension?.kernelRefusesScreen == true { throw MachineError.dimensionScreenUnsupported }
            dimensionSynced = instructions
            // The host waited and the board had nothing to do either: the machine rested.
            if worked == 0 { restInstructions += skippedSinceSync }
            skippedSinceSync = 0
            bus.dimensionIdle = bus.dimension?.idle == true
        }
        bus.syncSlotInterrupt()
    }

    /// How many instructions the host may run before the board has to catch up: few
    /// while its i860 works, so that the two keep step; while it idles, up to its next
    /// retrace signal, as nothing else can wake it but a write that ends the batch.
    private func dimensionBatchLimit() -> Int {
        let batch = Self.dimensionBatch * bus.speed.rawValue
        guard bus.dimensionIdle, let nanoseconds = bus.dimension?.nanosecondsToRetrace else { return batch }
        return max(batch, nanoseconds * bus.baseCPUFrequencyMHz / (bus.speed.deviceClocksPerInstruction * 1000))
    }

    /// Instructions counted in `instructions` that were passed over instead of executed,
    /// while the guest sat in an idle loop.
    private(set) var idleInstructions = 0
    /// Those of `idleInstructions` during which nothing else in the machine worked
    /// either: time a host that runs the machine as fast as it can may sleep through.
    /// A NeXTdimension board's i860 often works while the host's processor waits for it.
    private(set) var restInstructions = 0
    // A device access ended the last batch: the next instruction runs on its own.
    private var singleNext = false
    // Instructions run since the last memory write, device access or mode change, and how
    // many of them it takes before the machine looks for an idle loop.
    // While the screen is not the boards' own: when to look next for a kernel being loaded,
    // and until when. A kernel is loaded after the ROM has run. The ROM runs in supervisor
    // mode: the guest's own programs run at the same low addresses, in user mode, and are
    // no sign of a kernel to come.
    private var kernelCheckDue = 0
    private var kernelChecksEnd = 0
    private static let kernelCheckInterval = 1_000_000, kernelLoadTime = 500_000_000

    private var cleanRun = 0
    private var cleanNeeded = NeXTMachine.cleanMinimum
    private static let cleanMinimum = 256, cleanMaximum = 65_536
    private static let longestIdleLoop = 64

    /// Runs `limit` instructions, or fewer if the CPU stops. The result is the same as
    /// executing them one at a time with a device tick after each: the CPU runs in
    /// batches that end at the next device event, and an instruction that touches a device
    /// runs on its own, when device time is exact.
    ///
    /// With `skippingIdle`, a loop that only reads memory and returns to the very same
    /// processor state, like the kernel's wait for something to do, is not executed over
    /// and over: nothing but an interrupt can end it, so device time passes to the next
    /// event at once and the instructions are counted as run.
    func run(instructions limit: Int, skippingIdle: Bool = false) throws {
        var remaining = max(0, limit)
        while remaining > 0 {
            if instructions >= kernelCheckDue && bus.screen != .standard {
                kernelCheckDue = instructions + Self.kernelCheckInterval
                let pc = cpu.programCounter
                if (pc < 0x0002_0000 || (0x0100_0000..<0x0102_0000).contains(pc)) && cpu.registerSnapshot.status & 0x2000 != 0 {
                    kernelChecksEnd = instructions + Self.kernelLoadTime
                }
                if instructions < kernelChecksEnd { bus.extendKernelVideoMemory() }
            }
            let writes = bus.memoryWrites
            if !inputQueue.isEmpty || motion.dx != 0 || motion.dy != 0 { try deliverInput() }
            // The board catches up at every batch end; while the host single-steps through
            // a run of device accesses, that is once an instruction, and the nanosecond
            // arithmetic then costs more than the work it schedules. A few instructions of
            // the host are worth less than a microsecond to the board, so it waits for
            // them: its interrupt is late by that much at most.
            if hasDimension, instructions - dimensionSynced >= Self.dimensionMinimumSync { try syncDimension() }
            let level = bus.pendingInterruptLevel()
            // The library accepts a level-7 request regardless of SR's mask. Present
            // it only on a transition to 7, not repeatedly while the line stays high.
            if level != 0 && (level != 7 || previousInterruptLevel != 7) {
                try cpu.interrupt(level: level, memory: &bus)
            }
            previousInterruptLevel = level
            if cpu.isStopped { break }

            // Up to and including the tick that runs the next device event. A device
            // access in the instruction before this one has already settled that this one
            // runs on its own, and then none of this is worth working out.
            var batch = 1
            if !singleNext {
                batch = min(remaining, bus.quietInstructionCount() + 1)
                if hasDimension { batch = min(batch, dimensionBatchLimit()) }
                // Pointer movement goes out at a set instruction count.
                if motion.dx != 0 || motion.dy != 0 { batch = min(batch, max(1, motionDue - instructions)) }
                if skippingIdle && cleanRun < cleanNeeded { batch = min(batch, cleanNeeded - cleanRun) }
            }

            if singleNext || batch == 1 {
                bus.needsAttention = false
                let pc = try cpu.step(memory: &bus)
                instructions += 1
                watchShutdown(pc: pc)
                try bus.tick()
                remaining -= 1
                singleNext = bus.needsAttention
                cleanRun = singleNext || bus.memoryWrites != writes ? 0 : cleanRun + 1
                continue
            }
            if skippingIdle && cleanRun >= cleanNeeded {
                let limit = min(batch, Self.longestIdleLoop)
                let (ran, result) = try probeIdleLoop(limit: limit)
                remaining -= ran
                switch result {
                case .periodic:
                    cleanNeeded = Self.cleanMinimum
                    let skipped = batch - ran
                    try bus.advance(instructions: skipped)
                    instructions += skipped
                    idleInstructions += skipped
                    if hasDimension { skippedSinceSync += skipped } else { restInstructions += skipped }
                    remaining -= skipped
                case .unfinished where limit < Self.longestIdleLoop:
                    break // A device event came first; look again after it.
                default:
                    cleanRun = 0
                    cleanNeeded = min(cleanNeeded * 2, Self.cleanMaximum)
                }
                continue
            }
            let done = try runBatch(batch)
            remaining -= done
            let clean = done == batch && !singleNext && !bus.needsAttention && bus.memoryWrites == writes
            cleanRun = clean ? cleanRun + done : 0
        }
        if hasDimension { try syncDimension() }
    }

    /// The reference for `run`: one instruction, one device tick and one look at the
    /// interrupt lines at a time. Tests compare the two.
    func runStepwise(instructions limit: Int) throws {
        for _ in 0..<max(0, limit) {
            if !inputQueue.isEmpty || motion.dx != 0 || motion.dy != 0 { try deliverInput() }
            if hasDimension { try syncDimension() }
            let level = bus.interruptLevel
            if level != 0 && (level != 7 || previousInterruptLevel != 7) {
                try cpu.interrupt(level: level, memory: &bus)
            }
            previousInterruptLevel = level
            if cpu.isStopped { break }
            try cpu.step(memory: &bus)
            instructions += 1
            try bus.tick()
        }
        if hasDimension { try syncDimension() }
    }

    /// Runs up to `count` instructions as one batch and brings the devices up to date.
    /// Returns how many ran: fewer when the CPU's mode changed or the last one touched a
    /// device, and none when the first one did before device time was exact.
    private func runBatch(_ count: Int) throws -> Int {
        var done = 0
        var failure: (any Error)?
        bus.needsAttention = false
        bus.deviceTimeExact = false
        do {
            try cpu.run(memory: &bus, instructions: count, executed: &done)
        } catch is NeXTBus.DeviceTimeStale {
            singleNext = true
        } catch {
            failure = error
        }
        bus.deviceTimeExact = true
        instructions += done
        watchShutdown(pc: cpu.programCounter)
        try bus.catchUp(instructions: done)
        if let failure { throw failure }
        return done
    }

    private enum IdleProbe { case periodic, unfinished, busy }

    /// Runs instructions one at a time, `limit` at most, until the processor is back in
    /// exactly the state it starts in, having written no memory, touched no device and
    /// kept its interrupt mask: the loop it is in then repeats until an interrupt.
    private func probeIdleLoop(limit: Int) throws -> (ran: Int, result: IdleProbe) {
        guard model == .m68040 else { return (0, .busy) }
        let start = cpu.m68040
        let writes = bus.memoryWrites
        var ran = 0
        while ran < limit {
            let done = try runBatch(1)
            ran += done
            guard done == 1, !bus.needsAttention, bus.memoryWrites == writes,
                  cpu.m68040.statusRegister & 0x2700 == start.statusRegister & 0x2700
            else { return (ran, .busy) }
            if cpu.m68040 == start { return (ran, .periodic) }
        }
        return (ran, .unfinished)
    }
}
