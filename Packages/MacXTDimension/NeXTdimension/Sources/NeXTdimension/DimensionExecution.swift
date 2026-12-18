// Processor scheduling, retrace and idle detection from CLEANROOM_II.md, sections 4.11–4.12.
// Manual: Intel i860 Microprocessor Programmer's Reference Manual (240329-003), Appendix C (one
//   cycle per instruction or aligned pair).
import Foundation
import GuestScreen
import I860

public final class Dimension: @unchecked Sendable {
    public var cpu = I860()
    public var board: DimensionBoard
    public var instructionsPerMicrosecond = 33
    public private(set) var kernelRefusesScreen = false
    public private(set) var idleInstructions = 0
    public var idle: Bool { sleeping }

    private var time = 0
    private var displayDue = 1_000_000
    private var videoDue = 1_000_000
    private var displayIsBlank = false
    private var videoIsBlank = false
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

    public var nanosecondsToRetrace: Int { min(displayDue, videoDue) - time }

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
            if time == displayDue {
                board.displayBlank(displayIsBlank)
                displayIsBlank.toggle()
                displayDue += 1_000_000_000 / 136
            }
            if time == videoDue {
                board.videoBlank(videoIsBlank)
                videoIsBlank.toggle()
                videoDue += 1_000_000_000 / 120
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
