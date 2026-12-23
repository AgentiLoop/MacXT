// Processor scheduling, the display's vertical blanking and the wait loops the i860 sleeps
// through, from CLEANROOM_SPEC.md, sections 3.12–3.13.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003), Appendix C (one
//   cycle per instruction or aligned pair). The display's 68 pictures a second are the rate
//   NeXT's documentation gives for its displays; how long the blanking lasts is assumed
//   (CLEANROOM_SPEC.md 6.6).
import Foundation
import GuestScreen
import i860Xp

/// The board running in time.
///
/// The i860 mostly waits: it goes round a short loop until the host or the display changes
/// something. After each lap it is in the very state it was in before it, so a loop once found is
/// a clock face: how far round the hand is after any number of instructions is a division, and
/// only the last part of a lap has to be run. A board that sleeps like this ends up exactly
/// where one that runs every instruction does.
public final class Dimension: @unchecked Sendable {
    public var cpu = i860Xp()
    public var board: DimensionBoard
    public var instructionsPerMicrosecond = 50
    public private(set) var kernelRefusesScreen = false
    /// Instructions passed over without being run.
    public private(set) var idleInstructions = 0
    public var idle: Bool { waitLoop != nil }

    // MARK: Time

    /// Nanoseconds from one picture to the next, and of those the vertical blanking at the end.
    public static let framePeriod = 1_000_000_000 / 68
    public static let blankDuration = 1_000_000

    private var time = 0
    private var blankDue = Dimension.framePeriod - Dimension.blankDuration
    private var inBlank = false
    /// Thousandths of an instruction not yet owed as a whole one.
    private var fraction = 0
    /// Instructions the i860 is behind; below 0 when its last pair or trace went past the mark.
    private var due = 0

    // MARK: Waiting

    /// A loop the i860 goes round while the board stays as it was found.
    private struct WaitLoop {
        /// Instructions in one lap.
        let lap: Int
        let activity: Int
        let interruptRequest: Bool
    }

    private var waitLoop: WaitLoop?
    private var hostWrote = false
    /// Tests turn it off for the reference: every instruction run.
    var sleepsInWaitLoops = true

    /// The i860 is watched for so many instructions; if nothing it could notice happened in
    /// them, it is looked at for a loop. Each look in vain doubles the next watch.
    private var watch = Watch()
    private struct Watch {
        static let shortest = 256, longest = 16_384
        var span = shortest
        var left = shortest
        var activity = 0

        mutating func begin(at activity: Int) { (left, self.activity) = (span, activity) }
        mutating func widen() { span = min(span * 2, Self.longest) }
    }
    /// The longest loop looked for, in instructions or aligned pairs, and the instructions that
    /// must be owed for the look: it may not run ahead of time.
    private static let longestLap = 64

    private var wantsScreen: Bool

    public init(rom: Data, slot: Int = 2, banks: [Int]? = nil, screen: ScreenSize = .standard) {
        board = DimensionBoard(rom: rom, slot: slot, banks: banks ?? DimensionBoard.banks(screen), screen: screen)
        wantsScreen = screen != .standard
        cpu.reset()
    }

    public var nanosecondsToRetrace: Int { blankDue - time }

    public func reset() {
        board.resetRegisters()
        cpu.reset()
        wantsScreen = board.screen != .standard
        due = 0
        wake()
    }

    /// Lets time pass; what was done to the board before the call is there from its start.
    /// Answers the instructions run, without those of a wait loop.
    @discardableResult public func advance(nanoseconds: Int) -> Int {
        var remaining = max(0, nanoseconds)
        var executed = 0
        while remaining > 0 {
            let slice = min(remaining, nanosecondsToRetrace)
            time += slice
            remaining -= slice
            fraction += slice * instructionsPerMicrosecond
            executed += run(instructions: fraction / 1000)
            fraction %= 1000
            if time == blankDue {
                settle()
                inBlank.toggle()
                board.displayBlank(inBlank)
                blankDue += inBlank ? Self.blankDuration : Self.framePeriod - Self.blankDuration
            }
        }
        return executed
    }

    @discardableResult public func run(instructions count: Int) -> Int {
        if let loop = waitLoop {
            if hostWrote {
                // The write ended the host's batch: the time owed for it lies before the write,
                // and the i860 is where it was at the last catch-up. A reset is taken at once.
                idleInstructions += count
                wake()
                resetIfRequested()
                return 0
            }
            if board.activity == loop.activity, board.interruptRequest == loop.interruptRequest, !board.resetRequested {
                due += count
                passLaps()
                return 0
            }
            wake()
        }
        due += count
        if wantsScreen && cpu[.dirbase] & 0x80 == 0 {
            wantsScreen = false
            kernelRefusesScreen = !board.describeScreenToKernel()
        }
        let executed = execute()
        passLaps()
        return executed
    }

    /// The host is about to write to the board. An i860 in a wait loop first gets to where it is
    /// by now, so that it meets the change there.
    public func hostWillWrite() {
        guard waitLoop != nil, !hostWrote else { return }
        settle()
        hostWrote = true
    }

    // MARK: Running

    /// Runs what is due.
    private func execute() -> Int {
        let owed = due
        while true {
            resetIfRequested()
            if cpu.stopped {
                let executed = owed - due
                due = 0
                return executed
            }
            guard due > 0, waitLoop == nil else { break }
            let ran = cpu.run(memory: &board, instructions: min(due, max(1, watch.left)))
            due -= ran
            watch.left -= ran
            if watch.left <= 0, due >= 2 * Self.longestLap {
                if board.activity != watch.activity { watch.widen() } else if sleepsInWaitLoops { lookForLoop() }
                watch.begin(at: board.activity)
            }
        }
        return owed - due
    }

    private func resetIfRequested() {
        guard board.resetRequested else { return }
        board.resetRequested = false
        cpu.reset()
        wantsScreen = board.screen != .standard
    }

    /// Steps the i860 until it is back in the state it is in now, or not.
    private func lookForLoop() {
        let start = cpu
        defer { due -= Int(cpu.executed &- start.executed) }
        for _ in 0..<Self.longestLap {
            cpu.cycle(memory: &board)
            if board.activity != watch.activity || cpu.stopped { break }
            if cpu.hasSameState(as: start) {
                waitLoop = WaitLoop(lap: Int(cpu.executed &- start.executed), activity: board.activity,
                                    interruptRequest: board.interruptRequest)
                return
            }
        }
        watch.widen()
    }

    /// Passes over the whole laps that are due, which change nothing.
    private func passLaps() {
        guard let loop = waitLoop, due >= loop.lap else { return }
        let passed = due / loop.lap * loop.lap
        due -= passed
        idleInstructions += passed
    }

    /// Runs the part of a lap that is due, so that the i860 is where it would be had it run all
    /// along. It stays in the loop: any place on it is as good a start as another.
    func settle() {
        guard waitLoop != nil, due > 0 else { return }
        due -= cpu.run(memory: &board, instructions: due)
    }

    private func wake() {
        waitLoop = nil
        hostWrote = false
        watch.span = Watch.shortest
        watch.begin(at: board.activity)
    }
}
