// Clean-room per-instruction device timing: SCSI bursts, microsecond ticks, optical ECC steps,
// Ethernet passes and quiet-time fast-forward, written from CLEANROOM_SPEC.md (3.3) only.
// Manual: none. A fixed number of clocks for every instruction and the order in which the
//   devices are brought up to date are MacXT's own policy; each device's own timing is in its
//   module's manual or specification (MacXTChips, MacXTBoard).

import NeXTOpticalController

/// Device time, counted in board clocks (25 or 50 per microsecond). The CPU core is untimed:
/// every instruction is worth `NeXTBus.clocksPerInstruction` clocks, and the devices are
/// brought up to date one instruction (`tick`) or one quiet stretch (`advance`) at a time.
struct BusTiming {
    var baseCPUFrequencyMHz: Int

    /// Clocks since the machine was built.
    private var now = 0
    /// Clocks gathered toward the next SCSI DMA burst.
    private var scsiCredit = 0
    /// When each periodic duty is next owed.
    private var due = Deadlines()

    private struct Deadlines {
        var microsecond = 0
        var ethernet = 0
        var optical = 0
    }

    /// A SCSI burst costs one instruction's worth of device clocks, so SCSI bursts every
    /// instruction.
    private var clocksPerBurst: Int { step }
    /// Ethernet's pace when the chip names none, in microseconds.
    private static let ethernetIdlePace = 500

    init(baseCPUFrequencyMHz: Int) {
        self.baseCPUFrequencyMHz = baseCPUFrequencyMHz
    }

    private var step: Int { NeXTBus.clocksPerInstruction }

    private func clocks(microseconds: Int) -> Int { microseconds * baseCPUFrequencyMHz }

    // MARK: One instruction

    mutating func tick(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        try serveSCSI(board: &board, ram: &ram)
        now += step
        while now >= due.microsecond {
            due.microsecond += baseCPUFrequencyMHz
            try microsecond(board: &board, ram: &ram)
        }
        try serveOptical(board: &board, ram: &ram)
        try serveEthernet(board: &board, ram: &ram)
    }

    /// At most one burst a tick: a second burst with no guest instruction between them
    /// stalls NeXTSTEP 3.3's SCSI driver.
    private mutating func serveSCSI(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        guard !board.scsiQuiet else { return }
        scsiCredit += step
        guard scsiCredit >= clocksPerBurst else { return }
        scsiCredit -= clocksPerBurst
        try board.scsiIO(ram: &ram)
        if board.scsiQuiet { scsiCredit = 0 }
    }

    /// Everything that happens once a microsecond.
    private func microsecond(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        board.advanceMicrosecond()
        if board.soundOutputRunning { board.soundMicrosecond(ram: ram) }
        if board.dspActive { board.dspMicrosecond(ram: &ram) } else if board.dspDue { board.syncDSP() }
        if board.sccDMAActive { board.sccMicrosecond(ram: ram) }
        if board.floppyEventDue { try board.floppyEvent(ram: &ram) }
    }

    private mutating func serveOptical(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        guard now >= due.optical, try board.opticalECCStep(ram: &ram) else { return }
        let stepClocks = OpticalController.eccStepClocks * baseCPUFrequencyMHz
        due.optical = now + (stepClocks + 24) / 25
    }

    private mutating func serveEthernet(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        if let soon = board.ethernetPassWanted() {
            due.ethernet = min(due.ethernet, now + clocks(microseconds: soon))
        }
        guard now >= due.ethernet else { return }
        let pace = try board.ethernetIO(ram: &ram) ?? Self.ethernetIdlePace
        due.ethernet = now + clocks(microseconds: pace)
    }

    // MARK: Quiet stretches

    /// Instructions that can pass before any device needs more than its microsecond count
    /// moved on. A busy SCSI path allows none: it bursts every instruction.
    /// It is told the three things of the board it goes by, not handed the board: a board
    /// passed by value is copied whole, and this is asked before every batch.
    func quietInstructions(_ outlook: BoardRegisters.Outlook) -> Int {
        var until = min(due.ethernet, due.microsecond + clocks(microseconds: outlook.quietMicroseconds - 1))
        if outlook.opticalECCPending { until = min(until, due.optical) }
        var ticks = (until - now + step - 1) / step
        if !outlook.scsiQuiet { ticks = min(ticks, (clocksPerBurst - scsiCredit + step - 1) / step) }
        return max(1, ticks) - 1
    }

    /// Moves device time on by `count` instructions with the same outcome as `count` ticks.
    mutating func advance(instructions count: Int, board: inout BoardRegisters, ram: inout [UInt8]) throws {
        var remaining = count
        while remaining > 0 {
            let quiet = min(remaining, quietInstructions(board.outlook))
            if quiet > 0 {
                skip(quiet, board: &board)
                remaining -= quiet
            }
            if remaining > 0 {
                try tick(board: &board, ram: &ram)
                remaining -= 1
            }
        }
    }

    /// Jumps over instructions in which only whole microseconds go by, and SCSI credit
    /// short of a burst builds up.
    private mutating func skip(_ instructions: Int, board: inout BoardRegisters) {
        now += instructions * step
        if !board.scsiQuiet { scsiCredit += instructions * step }
        guard now >= due.microsecond else { return }
        let crossed = (now - due.microsecond) / baseCPUFrequencyMHz + 1
        due.microsecond += crossed * baseCPUFrequencyMHz
        board.pass(quietMicroseconds: crossed)
    }
}
