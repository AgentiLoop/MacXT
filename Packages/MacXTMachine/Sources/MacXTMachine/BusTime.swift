// The clocks of the boards, and device time following a processor that runs ahead of it in
// batches. From CLEANROOM_SPEC.md 3.1, 3.2.5 and 3.11 (DMA's stores).
// Manual: none; an instruction's fixed worth in clocks and the batches are MacXT's own.

import M68K
import NeXTInterfaceChip

extension NeXTBus {
    var baseCPUFrequencyMHz: Int { timing.baseCPUFrequencyMHz }
    /// Board clocks per instruction in use now (the ROM's 4 while the boot ROM runs).
    var clocksPerInstructionInUse: Int { timing.clocksPerInstruction }
    /// The clock this board's processor runs after the boot ROM.
    var cpuFrequencyMHz: Int { Self.cpuFrequencyMHz(turbo: turbo, model: model) }
    /// Guest instructions in a second of device time after the boot ROM.
    var instructionsPerSecond: Int { cpuFrequencyMHz * 1_000_000 / Self.clocksPerInstruction(model: model) }

    /// The processor clock: the 68040 at the real boards' 25 MHz, or 33 MHz on Turbo boards;
    /// the 68060 at 50 MHz, or 66 MHz on Turbo boards. Device time stays real time.
    static func cpuFrequencyMHz(turbo: Bool, model: CPUModel = .m68040) -> Int {
        switch model {
        case .m68040: return turbo ? 33 : 25
        case .m68060: return turbo ? 66 : 50
        }
    }

    /// Board clocks one instruction takes after the boot ROM: 4 for both processors.
    static func clocksPerInstruction(model: CPUModel) -> Int { clocksPerInstruction }

    /// The DSP's clocks per microsecond: the 50 MHz (66 MHz Turbo) it has always been given,
    /// whatever the processor.
    static func dspClockMHz(turbo: Bool) -> Int { turbo ? 66 : 50 }

    /// The clock while the boot ROM runs. The Rev 2.5 ROM's self test times its timer against
    /// the processor and fails with error c3 above 25 MHz; the turbo ROM passes at the full
    /// clock. The ROM always runs at 4 clocks an instruction.
    static func romCPUFrequencyMHz(turbo: Bool, model: CPUModel = .m68040) -> Int {
        turbo ? cpuFrequencyMHz(turbo: true, model: model) : 25
    }

    /// Device time follows the ROM's clock or the full clock from here on.
    mutating func useCPUClock(inROM: Bool) {
        timing.baseCPUFrequencyMHz = inROM ? Self.romCPUFrequencyMHz(turbo: turbo, model: model) : cpuFrequencyMHz
        timing.clocksPerInstruction = inROM ? Self.clocksPerInstruction : Self.clocksPerInstruction(model: model)
    }

    /// Instructions that take at least `microseconds` of device time, rounded up.
    static func instructions(forMicroseconds microseconds: Int, turbo: Bool = false, model: CPUModel = .m68040) -> Int {
        let cost = clocksPerInstruction(model: model)
        return (microseconds * cpuFrequencyMHz(turbo: turbo, model: model) + cost - 1) / cost
    }

    /// At the clock in use now (the ROM's while the boot ROM runs).
    func instructions(forMicroseconds microseconds: Int) -> Int {
        let cost = timing.clocksPerInstruction
        return (microseconds * baseCPUFrequencyMHz + cost - 1) / cost
    }

    /// Device time for one instruction.
    mutating func tick() throws {
        try timing.advanceDevicesByOneInstruction(board: &board, ram: &ramBytes)
        noteDMAStores()
    }

    /// DMA wrote RAM since the last look: that is a change the page counters did not see. It
    /// advances the counters of the pages it reached (the span from its first to its last
    /// store), so that only blocks and searches over those pages have to look again.
    @inline(__always) private mutating func noteDMAStores() {
        let stores = board.dma.memoryStores
        guard stores != dmaStoresSeen else { return }
        dmaStoresSeen = stores
        if let span = board.dma.takeStoredSpan() { ramPages.wrote(from: span.lowerBound, count: span.count) } else { ramEpoch &+= 1 }
    }

    /// Instructions that may pass before a device needs more than its clock moved on.
    mutating func quietInstructionCount() -> Int { timing.calmInstructions(board: &board) }

    mutating func advance(instructions count: Int) throws {
        // In a calm no device has a turn, so none has stored anything either.
        if timing.passCalmly(count, board: &board) { return }
        try timing.advance(instructions: count, board: &board, ram: &ramBytes)
        noteDMAStores()
    }

    /// Brings device time up to a batch the CPU has run. A RESET in the batch was its last
    /// instruction: the devices are reset before that instruction's own time passes. Time a
    /// device access already brought forward inside the batch is not passed twice.
    mutating func catchUp(instructions count: Int) throws {
        let owed = count - batchCaughtUp
        batchDone = 0
        batchCaughtUp = 0
        guard resetOwed else { return try advance(instructions: owed) }
        try advance(instructions: owed - 1)
        resetOwed = false
        resetDevices()
        try advance(instructions: 1)
    }

    mutating func resetDevices() {
        guard deviceTimeExact else {
            resetOwed = true
            needsAttention = true
            return
        }
        timing.disturb()
        board.reset()
        pvBlock?.reset()
        chip = InterfaceChip()
    }

    /// The CPU, before each instruction of a batch: how many of the batch's are done.
    @inline(__always) mutating func runProgress(_ executed: Int) { batchDone = executed }

    /// Inside a batch, before a device access: device time up to the instruction making it.
    @inline(never) mutating func bringDeviceTimeForward() throws {
        try advance(instructions: batchDone - batchCaughtUp)
        batchCaughtUp = batchDone
        deviceTimeExact = true
    }
}
