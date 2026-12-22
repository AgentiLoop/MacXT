// Processor scheduling, the display's vertical blanking and idle detection, from
// CLEANROOM_SPEC.md, sections 3.12–3.13.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003), Appendix C (one
//   cycle per instruction or aligned pair). The display's 68 pictures a second are the rate
//   NeXT's documentation gives for its displays; how long the blanking lasts is assumed
//   (CLEANROOM_SPEC.md 6.6).
import Foundation
import GuestScreen
import i860Xp

public final class Dimension: @unchecked Sendable {
    public var cpu = i860Xp()
    public var board: DimensionBoard
    public var instructionsPerMicrosecond = 50
    public private(set) var kernelRefusesScreen = false
    public private(set) var idleInstructions = 0
    public var idle: Bool { sleeping }

    /// Nanoseconds from one picture to the next, and of those the vertical blanking at the end.
    public static let framePeriod = 1_000_000_000 / 68
    public static let blankDuration = 1_000_000

    private var time = 0
    private var blankDue = Dimension.framePeriod - Dimension.blankDuration
    private var inBlank = false
    private var fraction = 0
    private var wantsScreen: Bool
    private var sleeping = false
    private var sleepActivity = 0
    private var sleepInterrupt = false
    private var quietRuns = 0
    private var inspectionThreshold = 2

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
        sleeping = false
        quietRuns = 0
    }

    @discardableResult public func advance(nanoseconds: Int) -> Int {
        var remaining = max(0, nanoseconds)
        var executed = 0
        while remaining > 0 {
            let slice = min(remaining, nanosecondsToRetrace)
            time += slice
            remaining -= slice
            fraction += slice * instructionsPerMicrosecond
            let count = fraction / 1000
            fraction %= 1000
            executed += run(instructions: count)
            if time == blankDue {
                inBlank.toggle()
                board.displayBlank(inBlank)
                blankDue += inBlank ? Self.blankDuration : Self.framePeriod - Self.blankDuration
            }
        }
        return executed
    }

    @discardableResult public func run(instructions count: Int) -> Int {
        var budget = count
        if sleeping {
            if board.activity == sleepActivity && board.interruptRequest == sleepInterrupt && !board.resetRequested {
                idleInstructions += budget
                return 0
            }
            sleeping = false
            if budget > 2700 {
                idleInstructions += budget - 2700
                budget = 2700
            }
        }
        if wantsScreen && cpu[.dirbase] & 0x80 == 0 {
            wantsScreen = false
            kernelRefusesScreen = !board.describeScreenToKernel()
        }
        let initialActivity = board.activity
        var executed = 0
        while true {
            if board.resetRequested {
                board.resetRequested = false
                cpu.reset()
                wantsScreen = board.screen != .standard
            }
            if executed >= budget || cpu.stopped { break }
            executed += cpu.run(memory: &board, instructions: budget - executed)
        }
        if board.activity != initialActivity || cpu.stopped {
            quietRuns = 0
        } else {
            quietRuns += 1
            if quietRuns >= inspectionThreshold {
                let saved = cpu
                for _ in 0..<64 {
                    cpu.cycle(memory: &board)
                    if board.activity != initialActivity { break }
                    if cpu.hasSameState(as: saved) {
                        sleeping = true
                        sleepActivity = board.activity
                        sleepInterrupt = board.interruptRequest
                        inspectionThreshold = 2
                        break
                    }
                }
                if !sleeping {
                    quietRuns = 0
                    inspectionThreshold = min(64, inspectionThreshold * 2)
                }
            }
        }
        return executed
    }
}
