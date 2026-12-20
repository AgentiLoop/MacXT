// Per-instruction device timing: SCSI bursts, microsecond ticks, the optical block store,
// Ethernet passes and quiet-time fast-forward, written from CLEANROOM_SPEC.md (3.3) only.
// Manual: none. A fixed number of clocks for every instruction and the order in which the
//   devices are brought up to date are MacXT's own policy; each device's own timing is in its
//   module's manual or specification (MacXTChips, MacXTBoard).

/// Device time, counted in board clocks (25 or 50 per microsecond). The CPU core is untimed:
/// every instruction is worth `NeXTBus.clocksPerInstruction` clocks, and the devices are
/// brought up to date one instruction (`advanceDevicesByOneInstruction`) or one quiet stretch
/// (`advance`) at a time.
struct BusTiming {
    var baseCPUFrequencyMHz: Int
    /// Board clocks one instruction is worth: 4 for the 68040 and for any processor in the
    /// boot ROM, 2 for the 68060 after it (`NeXTBus.clocksPerInstruction(model:)`).
    var clocksPerInstruction: Int

    /// Clocks since the machine was built.
    private var boardClocksElapsed = 0
    /// Clocks gathered toward the next SCSI DMA burst.
    private var scsiBurstCreditClocks = 0
    /// When each periodic duty is next owed, in board clocks.
    private var nextDeadlines = PeriodicDeviceDeadlines()

    private struct PeriodicDeviceDeadlines {
        var nextMicrosecondClock = 0
        var nextEthernetPassClock = 0
    }

    /// A SCSI burst costs one instruction's worth of device clocks, so SCSI bursts every
    /// instruction.
    private var clocksPerSCSIBurst: Int { clocksPerInstruction }
    /// Ethernet's pace when the chip names none, in microseconds.
    private static let ethernetIdlePaceMicroseconds = 500

    init(baseCPUFrequencyMHz: Int, clocksPerInstruction: Int = NeXTBus.clocksPerInstruction) {
        self.baseCPUFrequencyMHz = baseCPUFrequencyMHz
        self.clocksPerInstruction = clocksPerInstruction
    }

    private func boardClocks(forMicroseconds microseconds: Int) -> Int { microseconds * baseCPUFrequencyMHz }

    // MARK: One instruction

    mutating func advanceDevicesByOneInstruction(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        try serveSCSIBurstIfEarned(board: &board, ram: &ram)
        boardClocksElapsed += clocksPerInstruction
        while boardClocksElapsed >= nextDeadlines.nextMicrosecondClock {
            nextDeadlines.nextMicrosecondClock += baseCPUFrequencyMHz
            try runMicrosecondDuties(board: &board, ram: &ram)
        }
        if board.opticalWaiting { board.opticalService(ram: &ram) }
        try serveEthernetIfDue(board: &board, ram: &ram)
    }

    /// At most one burst a tick: a second burst with no guest instruction between them
    /// stalls NeXTSTEP 3.3's SCSI driver.
    private mutating func serveSCSIBurstIfEarned(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        guard !board.scsiQuiet else { return }
        scsiBurstCreditClocks += clocksPerInstruction
        guard scsiBurstCreditClocks >= clocksPerSCSIBurst else { return }
        scsiBurstCreditClocks -= clocksPerSCSIBurst
        try board.scsiIO(ram: &ram)
        if board.scsiQuiet { scsiBurstCreditClocks = 0 }
    }

    /// Everything that happens once a microsecond.
    private func runMicrosecondDuties(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        board.advanceMicrosecond()
        if board.soundOutputRunning { board.soundMicrosecond(ram: ram) }
        if board.dspActive { try board.dspMicrosecond(ram: &ram) } else if board.dspDue { board.syncDSP() }
        if board.sccDMAActive { board.sccMicrosecond(ram: ram) }
        if board.floppyEventDue { try board.floppyEvent(ram: &ram) }
    }

    private mutating func serveEthernetIfDue(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        if let requestedDelayMicroseconds = board.ethernetPassWanted() {
            nextDeadlines.nextEthernetPassClock = min(nextDeadlines.nextEthernetPassClock,
                                                      boardClocksElapsed + boardClocks(forMicroseconds: requestedDelayMicroseconds))
        }
        guard boardClocksElapsed >= nextDeadlines.nextEthernetPassClock else { return }
        let paceMicroseconds = try board.ethernetIO(ram: &ram) ?? Self.ethernetIdlePaceMicroseconds
        nextDeadlines.nextEthernetPassClock = boardClocksElapsed + boardClocks(forMicroseconds: paceMicroseconds)
    }

    // MARK: Quiet stretches

    /// Instructions that can pass before any device needs more than its microsecond count
    /// moved on. A busy SCSI path allows none: it bursts every instruction.
    /// It is told the three things of the board it goes by, not handed the board: a board
    /// passed by value is copied whole, and this is asked before every batch.
    func instructionsUntilNextDeviceDeadline(_ outlook: BoardRegisters.Outlook) -> Int {
        var earliestDeadlineClock = min(nextDeadlines.nextEthernetPassClock,
                                        nextDeadlines.nextMicrosecondClock
                                            + boardClocks(forMicroseconds: outlook.quietMicroseconds - 1))
        if outlook.opticalWaiting { earliestDeadlineClock = boardClocksElapsed }
        var instructionsUntilDeadline = (earliestDeadlineClock - boardClocksElapsed + clocksPerInstruction - 1)
            / clocksPerInstruction
        if !outlook.scsiQuiet {
            let instructionsUntilSCSIBurst = (clocksPerSCSIBurst - scsiBurstCreditClocks + clocksPerInstruction - 1)
                / clocksPerInstruction
            instructionsUntilDeadline = min(instructionsUntilDeadline, instructionsUntilSCSIBurst)
        }
        return max(1, instructionsUntilDeadline) - 1
    }

    /// Moves device time on by `count` instructions with the same outcome as `count` ticks.
    mutating func advance(instructions count: Int, board: inout BoardRegisters, ram: inout [UInt8]) throws {
        var instructionsRemaining = count
        while instructionsRemaining > 0 {
            let quietInstructionCount = min(instructionsRemaining, instructionsUntilNextDeviceDeadline(board.outlook))
            if quietInstructionCount > 0 {
                skipQuietInstructions(quietInstructionCount, board: &board)
                instructionsRemaining -= quietInstructionCount
            }
            if instructionsRemaining > 0 {
                try advanceDevicesByOneInstruction(board: &board, ram: &ram)
                instructionsRemaining -= 1
            }
        }
    }

    /// Jumps over instructions in which only whole microseconds go by, and SCSI credit
    /// short of a burst builds up.
    private mutating func skipQuietInstructions(_ instructionCount: Int, board: inout BoardRegisters) {
        boardClocksElapsed += instructionCount * clocksPerInstruction
        if !board.scsiQuiet { scsiBurstCreditClocks += instructionCount * clocksPerInstruction }
        guard boardClocksElapsed >= nextDeadlines.nextMicrosecondClock else { return }
        let microsecondsCrossed = (boardClocksElapsed - nextDeadlines.nextMicrosecondClock) / baseCPUFrequencyMHz + 1
        nextDeadlines.nextMicrosecondClock += microsecondsCrossed * baseCPUFrequencyMHz
        board.pass(quietMicroseconds: microsecondsCrossed)
    }
}
