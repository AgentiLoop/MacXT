import NeXTOpticalController
import Foundation

struct BusTiming {
    let speed: MachineSpeed
    let baseCPUFrequencyMHz: Int
    private var clocks = 0
    private var scsiClocks = 0
    private var ethernetDue = 0
    private var opticalDue = 0
    private var microsecondDue = 0

    /// Advances device time by one instruction and runs device events that fall due.
    mutating func tick(board: inout BoardRegisters, ram: inout [UInt8]) throws {
        // One 16-byte burst a tick at most, at a rate counted in device clocks — one
        // burst every four, which is one an instruction at 1x — so that the Super
        // Charger changes the processor's speed and not the disk's.
        //
        // Two bursts served inside one tick, with no instruction of the guest's between
        // them, stop NeXTSTEP 3.3's driver dead. Measured on a NeXTcube Turbo with the
        // Rev 3.3 v74 ROM: a burst every two clocks at 1x, which is two a tick, logs
        // "sd0 (0,0): scsi_timer: timeout op:0x28" on the first large read of the boot,
        // retries and never reaches the Workspace, while those very same 16.5 bursts a
        // microsecond at Super Charger 2x — one a tick, an instruction being two clocks
        // there — boot to the File Viewer in the usual 60 device seconds. The rate is
        // not what the driver minds; being served twice without running in between is.
        // A burst every clock (four a tick) happens to boot as well, so the fault is not
        // simply "more than one": it is not understood, and this keeps the machine on
        // the side of it that every measurement so far has found sound.
        //
        // The controller is left alone entirely while it has nothing in hand: this runs
        // on every instruction, and a machine not using its disk was paying for it.
        if !board.scsiQuiet {
            scsiClocks += speed.deviceClocksPerInstruction
            if scsiClocks >= NeXTBus.clocksPerInstruction {
                scsiClocks -= NeXTBus.clocksPerInstruction
                try board.scsiIO(ram: &ram)
                if board.scsiQuiet { scsiClocks = 0 }
            }
        }
        clocks += speed.deviceClocksPerInstruction
        while clocks >= microsecondDue {
            microsecondDue += baseCPUFrequencyMHz
            board.advanceMicrosecond()
            if board.soundOutputActive { board.soundMicrosecond(ram: ram) }
            if board.dspActive { board.dspMicrosecond(ram: &ram) }
            if board.sccDMAActive { board.sccMicrosecond(ram: ram) }
            if board.floppyEventDue { try board.floppyEvent(ram: &ram) }
        }
        if clocks >= opticalDue, try board.opticalECCStep(ram: &ram) {
            opticalDue = clocks + (OpticalController.eccStepClocks * baseCPUFrequencyMHz + NeXTBus.clocksPerMicrosecond - 1) / NeXTBus.clocksPerMicrosecond
        }
        if let soon = board.ethernetPassWanted() { ethernetDue = min(ethernetDue, clocks + soon * baseCPUFrequencyMHz) }
        guard clocks >= ethernetDue else { return }
        ethernetDue = clocks + (try board.ethernetIO(ram: &ram) ?? 500) * baseCPUFrequencyMHz
    }

    /// How many of the coming `tick` calls do nothing but count time: all those before
    /// the next device event. None while the SCSI controller transfers data, which it
    /// does a burst per instruction.
    func quietInstructions(board: BoardRegisters) -> Int {
        guard board.scsiQuiet else { return 0 }
        var due = min(ethernetDue, microsecondDue + (board.quietMicroseconds - 1) * baseCPUFrequencyMHz)
        if board.opticalECCPending { due = min(due, opticalDue) }
        // The first tick to reach `due` runs the event.
        let perInstruction = speed.deviceClocksPerInstruction
        return max(1, (due - clocks + perInstruction - 1) / perInstruction) - 1
    }

    /// Advances device time by `count` instructions, exactly as that many `tick` calls.
    mutating func advance(instructions count: Int, board: inout BoardRegisters, ram: inout [UInt8]) throws {
        var left = count
        while left > 0 {
            let quiet = min(left, quietInstructions(board: board))
            if quiet > 0 {
                clocks += quiet * speed.deviceClocksPerInstruction
                if clocks >= microsecondDue {
                    let crossed = (clocks - microsecondDue) / baseCPUFrequencyMHz + 1
                    microsecondDue += crossed * baseCPUFrequencyMHz
                    board.pass(quietMicroseconds: crossed)
                }
                left -= quiet
            }
            if left > 0 {
                try tick(board: &board, ram: &ram)
                left -= 1
            }
        }
    }
}
