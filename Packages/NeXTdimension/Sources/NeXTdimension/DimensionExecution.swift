import Foundation
import I860

/// One of the board's two retrace signals: it flips between showing and blanking every
/// half period, the first flip coming at 1 ms.
private struct Beam {
    let halfPeriod: UInt64
    var due: UInt64 = 1_000_000
    var blanking = false

    init(hertz: UInt64) { halfPeriod = 1_000_000_000 / (2 * hertz) }

    /// If the beam's moment has come, returns whether it now blanks and moves on.
    mutating func flip(at clock: UInt64) -> Bool? {
        guard clock >= due else { return nil }
        defer { blanking.toggle(); due += halfPeriod }
        return blanking
    }
}

/// What is known about a guest that may be spinning in an idle loop.
private struct IdleWatch {
    var asleep = false
    var activityWhenAsleep = 0
    var interruptWhenAsleep = false
    var quietRuns = 0
    var quietRunsBeforeLooking = 2

    /// A wake-up is assumed to have happened late in the period it was noticed in.
    static let wakeAllowance = 2_700
    static let longestLoop = 64
}

/// A NeXTdimension in a slot: its board and its i860, kept in step with machine time.
///
/// The i860 runs `instructionsPerMicrosecond` instructions for each microsecond of machine
/// time; the board's display (68 Hz) and video (60 Hz) retrace signals are raised on the way.
/// When the guest is seen to loop in place without touching the board, it is left asleep
/// until the board or its interrupt line changes. Use from one thread at a time.
public final class Dimension: @unchecked Sendable {
    public var cpu = I860XR()
    public var board: DimensionBoard
    public var instructionsPerMicrosecond = 33

    /// True when a bigger-than-standard screen was asked for but the loaded ND kernel could
    /// not be adjusted to it.
    public private(set) var kernelRefusesScreen = false
    public private(set) var idleInstructions = 0
    public var idle: Bool { watch.asleep }

    private var clock: UInt64 = 0
    private var owedThousandths = 0
    private var display = Beam(hertz: 68)
    private var video = Beam(hertz: 60)
    private var watch = IdleWatch()
    private var kernelWantsScreen: Bool

    public init(rom: Data, slot: Int = 2, banks: [Int]? = nil, screen: ScreenSize = .standard) {
        board = DimensionBoard(rom: rom, slot: slot, banks: banks ?? DimensionBoard.banks(screen), screen: screen)
        kernelWantsScreen = screen != .standard
        cpu.reset()
    }

    /// Time until the next retrace event.
    public var nanosecondsToRetrace: Int { Int(min(display.due, video.due) - clock) }

    /// The reset button: registers and processor, not memory.
    public func reset() {
        board.resetRegisters()
        cpu.reset()
        kernelWantsScreen = board.screen != .standard
        watch.asleep = false
        watch.quietRuns = 0
    }

    // MARK: Time

    /// Moves machine time on, running the i860 and raising retrace on the way. Returns the
    /// instructions really executed (time spent asleep does not count).
    @discardableResult
    public func advance(nanoseconds: Int) -> Int {
        var remaining = UInt64(max(nanoseconds, 0))
        var executed = 0
        while remaining > 0 {
            let slice = min(remaining, min(display.due, video.due) - clock)
            clock += slice
            remaining -= slice
            owedThousandths += Int(slice) * instructionsPerMicrosecond
            executed += run(instructions: owedThousandths / 1000)
            owedThousandths %= 1000
            if let blank = display.flip(at: clock) { board.displayBlank(blank) }
            if let blank = video.flip(at: clock) { board.videoBlank(blank) }
        }
        return executed
    }

    // MARK: Execution

    /// Runs up to `count` instructions, or none while the guest is asleep in an idle loop.
    @discardableResult
    public func run(instructions count: Int) -> Int {
        var budget = count
        if watch.asleep {
            guard somethingHappenedWhileAsleep else {
                idleInstructions += count
                return 0
            }
            watch.asleep = false
            let skipped = max(0, budget - IdleWatch.wakeAllowance)
            idleInstructions += skipped
            budget -= skipped
        }
        if kernelWantsScreen && cpu[.dirbase] & 0x80 == 0 {   // CS8 off: the kernel is in RAM
            kernelWantsScreen = false
            kernelRefusesScreen = !board.describeScreenToKernel()
        }

        let activityBefore = board.activity
        let done = execute(budget)
        if board.activity != activityBefore || cpu.isHalted {
            watch.quietRuns = 0
        } else {
            watch.quietRuns += 1
            if watch.quietRuns >= watch.quietRunsBeforeLooking { lookForIdleLoop(since: activityBefore) }
        }
        return done
    }

    private var somethingHappenedWhileAsleep: Bool {
        board.activity != watch.activityWhenAsleep
            || board.interruptRequest != watch.interruptWhenAsleep
            || board.resetRequested
    }

    /// Runs the processor for `budget` instructions, taking any reset the guest asks for.
    private func execute(_ budget: Int) -> Int {
        var left = budget
        repeat {
            if board.resetRequested {
                board.resetRequested = false
                cpu.reset()
                kernelWantsScreen = board.screen != .standard
            }
            guard left > 0, !cpu.isHalted else { break }
            left -= cpu.run(memory: &board, instructions: left)
        } while true
        return budget - left
    }

    /// Steps the processor a few cycles at a time: if it comes back to exactly the state it
    /// started in without touching the board, it is looping in place and can sleep.
    private func lookForIdleLoop(since activity: Int) {
        let start = cpu
        for _ in 0..<IdleWatch.longestLoop {
            cpu.cycle(memory: &board)
            guard board.activity == activity else { break }
            if cpu.hasSameState(as: start) {
                watch.asleep = true
                watch.activityWhenAsleep = board.activity
                watch.interruptWhenAsleep = board.interruptRequest
                watch.quietRunsBeforeLooking = 2
                return
            }
        }
        watch.quietRuns = 0
        watch.quietRunsBeforeLooking = min(2 * watch.quietRunsBeforeLooking, IdleWatch.longestLoop)
    }
}
