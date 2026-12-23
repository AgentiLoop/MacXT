// Per-instruction device timing: SCSI bursts, microsecond ticks, the optical block store,
// Ethernet passes and the calm between them, written from CLEANROOM_SPEC.md (3.3) only.
// Manual: none. A fixed number of clocks for every instruction and the order in which the
//   devices are brought up to date are MacXT's own policy; each device's own timing is in its
//   module's manual or specification (MacXTChips, MacXTBoard).

/// Device time, counted in board clocks (25 or 50 per microsecond). The CPU core is untimed:
/// every instruction is worth `clocksPerInstruction` clocks.
///
/// Most instructions need nothing of any device: only the clock moves. How many such
/// instructions lie ahead, the *calm*, is worked out once by asking every device for its
/// deadline, and then used up. All deadlines are points in time, so what is left of a calm is
/// exactly what asking again would give, until a device is touched or has its turn. A guest
/// that polls the microsecond clock moves device time a few instructions at each poll: that
/// is now one subtraction, where it was a question to every device.
struct BusTiming {
    var baseCPUFrequencyMHz: Int { didSet { disturb() } }
    /// Board clocks one instruction is worth (`NeXTBus.clocksPerInstruction(model:)`).
    var clocksPerInstruction: Int { didSet { disturb() } }

    /// Clocks since the machine was built, and the clocks at which the next microsecond and
    /// the next Ethernet pass are owed.
    private var now = 0
    private var nextMicrosecond = 0
    private var nextEthernetPass = 0
    /// Instructions known to need nothing but the clock; 0 when that is not known.
    private var calm = 0

    /// Ethernet's pace when the chip names none, in microseconds.
    private static let ethernetIdlePace = 500

    init(baseCPUFrequencyMHz: Int, clocksPerInstruction: Int = NeXTBus.clocksPerInstruction) {
        self.baseCPUFrequencyMHz = baseCPUFrequencyMHz
        self.clocksPerInstruction = clocksPerInstruction
    }

    // MARK: The calm

    /// A device was touched, so its deadline may have moved. Whoever changes the board other
    /// than through this type says so here.
    @inline(__always) mutating func disturb() { calm = 0 }

    /// Instructions that can pass before any device needs more than its clock moved on.
    @inline(__always) mutating func calmInstructions(board: inout BoardRegisters) -> Int {
        if calm == 0 { calm = instructionsUntilNextDeviceDeadline(board.outlook) }
        return calm
    }

    /// The same, asked of the devices. A busy SCSI path and a waiting optical block allow none:
    /// they have a turn at every instruction. It is told the three things of the board it goes
    /// by, not handed the board: a board passed by value is copied whole.
    func instructionsUntilNextDeviceDeadline(_ outlook: BoardRegisters.Outlook) -> Int {
        guard outlook.scsiQuiet, !outlook.opticalWaiting else { return 0 }
        let deadline = min(nextEthernetPass, nextMicrosecond + (outlook.quietMicroseconds - 1) * baseCPUFrequencyMHz)
        return max(1, (deadline - now + clocksPerInstruction - 1) / clocksPerInstruction) - 1
    }

    /// Moves device time on by `count` instructions if they are known to be calm.
    @inline(__always) mutating func passCalmly(_ count: Int, board: inout BoardRegisters) -> Bool {
        guard count <= calm else { return false }
        if count > 0 { useCalm(count, board: &board) }
        return true
    }

    @inline(__always) private mutating func useCalm(_ count: Int, board: inout BoardRegisters) {
        calm -= count
        now += count * clocksPerInstruction
        guard now >= nextMicrosecond else { return }
        let crossed = (now - nextMicrosecond) / baseCPUFrequencyMHz + 1
        nextMicrosecond += crossed * baseCPUFrequencyMHz
        board.pass(quietMicroseconds: crossed)
    }

    // MARK: Moving time

    /// Moves device time on by `count` instructions with the same outcome as `count` ticks.
    mutating func advance(instructions count: Int, board: inout BoardRegisters, ram: inout [UInt8]) throws {
        var left = count
        while left > 0 {
            let passed = min(left, calmInstructions(board: &board))
            if passed > 0 { useCalm(passed, board: &board) }
            left -= passed
            guard left > 0 else { return }
            try advanceDevicesByOneInstruction(board: &board, ram: &ram)
            left -= 1
        }
    }

    /// One tick: an instruction in which every device that is due has its turn.
    mutating func advanceDevicesByOneInstruction(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        disturb()
        // At most one burst a tick: a second burst with no guest instruction between them
        // stalls NeXTSTEP 3.3's SCSI driver.
        if !board.scsiQuiet { try board.scsiIO(ram: &ram) }
        now += clocksPerInstruction
        while now >= nextMicrosecond {
            nextMicrosecond += baseCPUFrequencyMHz
            try microsecond(board: &board, ram: &ram)
        }
        if board.opticalWaiting { board.opticalService(ram: &ram) }
        try passEthernetIfDue(board: &board, ram: &ram)
    }

    /// Everything that happens once a microsecond.
    private func microsecond(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        board.advanceMicrosecond()
        if board.soundOutputRunning { board.soundMicrosecond(ram: ram) }
        if board.soundInputRunning { board.soundInMicrosecond(ram: &ram) }
        if board.dspActive { try board.dspMicrosecond(ram: &ram) } else if board.dspDue { board.syncDSP() }
        if board.sccDMAActive { board.sccMicrosecond(ram: ram) }
        if board.floppyEventDue { try board.floppyEvent(ram: &ram) }
        if board.opticalEventDue { board.opticalEvent(ram: &ram) }
    }

    private mutating func passEthernetIfDue(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        if let soon = board.ethernetPassWanted() {
            nextEthernetPass = min(nextEthernetPass, now + soon * baseCPUFrequencyMHz)
        }
        guard now >= nextEthernetPass else { return }
        let pace = try board.ethernetIO(ram: &ram) ?? Self.ethernetIdlePace
        nextEthernetPass = now + pace * baseCPUFrequencyMHz
    }
}
