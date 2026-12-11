// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import Foundation
import I860

/// A NeXTdimension board in a NextBus slot: its memory and devices, its i860, and the
/// time they keep. The host's processor reaches `board` through the bus; the machine
/// calls `advance` with the time that passed for it.
///
/// A class, so that the bus refers to the board instead of holding it: read from an
/// optional structure, a single flag of it costs a copy of the processor and all.
/// Like the rest of a machine it is used from one thread at a time.
public final class Dimension: @unchecked Sendable {
    public var cpu = I860XR()
    public var board: DimensionBoard

    /// i860 instructions per microsecond of machine time: a 33 MHz processor taken to
    /// execute an instruction a clock.
    public var instructionsPerMicrosecond = 33
    // Machine time in nanoseconds, and what is owed to the i860 in thousandths of an
    // instruction.
    private var clock: UInt64 = 0
    private var owed = 0
    // The display blanks 68 times a second and the video output 60 times, each for
    // half its period, first 1 ms after reset.
    private static let displayHalfPeriod: UInt64 = 1_000_000_000 / 136
    private static let videoHalfPeriod: UInt64 = 1_000_000_000 / 120
    private var displayDue: UInt64 = 1_000_000
    private var videoDue: UInt64 = 1_000_000
    private var displayBlank = false
    private var videoBlank = false

    public init(rom: Data, slot: Int = 2, banks: [Int]? = nil, screen: ScreenSize = .standard) {
        board = DimensionBoard(rom: rom, slot: slot, banks: banks ?? DimensionBoard.banks(screen), screen: screen)
        kernelNeedsScreen = screen != .standard
        cpu.reset()
    }

    // With another screen than NeXT's own, the i860's kernel is told of it when it
    // starts: the processor has then left the boot ROM's CS8 mode, and the host has
    // loaded the kernel before it let the processor go.
    private var kernelNeedsScreen: Bool
    /// Set when the kernel that was loaded is not one whose screen can be changed.
    public private(set) var kernelRefusesScreen = false

    /// Advances the board by `nanoseconds` of machine time: the i860 runs its share of
    /// instructions, and the retrace signals change when they are due. Returns the
    /// instructions the i860 executed: none while it idles.
    @discardableResult
    public func advance(nanoseconds: Int) -> Int {
        var remaining = UInt64(max(0, nanoseconds))
        var worked = 0
        while remaining > 0 {
            let slice = min(remaining, min(displayDue, videoDue) - clock)
            clock += slice
            remaining -= slice
            owed += Int(slice) * instructionsPerMicrosecond
            let instructions = owed / 1000
            owed %= 1000
            worked += run(instructions: instructions)
            if clock >= displayDue {
                board.displayBlank(displayBlank)
                displayBlank.toggle()
                displayDue += Self.displayHalfPeriod
            }
            if clock >= videoDue {
                board.videoBlank(videoBlank)
                videoBlank.toggle()
                videoDue += Self.videoHalfPeriod
            }
        }
        return worked
    }

    /// Machine time, in nanoseconds, until a retrace signal next changes.
    public var nanosecondsToRetrace: Int { Int(min(displayDue, videoDue) - clock) }

    /// The machine's reset button: the i860 and the board's registers, not its memory.
    public func reset() {
        board.resetRegisters()
        cpu.reset()
        kernelNeedsScreen = board.screen != .standard
        idle = false
        quietCalls = 0
    }

    /// Instructions passed over instead of executed while the i860 sat in an idle loop.
    public private(set) var idleInstructions = 0
    // The i860 is in a loop that only reads main memory and returns to the very same
    // state, as its kernel is while it has nothing to do: until the board's memory or
    // devices change (`activity`) or the INT pin does, running it changes nothing.
    public private(set) var idle = false
    private var idleActivity = 0
    private var idleInterrupt = false
    // Calls in a row that changed nothing on the board, and how many it takes before
    // the processor is watched for such a loop.
    private var quietCalls = 0
    private var quietNeeded = 2
    private static let longestIdleLoop = 64
    // The most an idling processor that something has woken runs in the call that finds
    // it woken. What woke it happened somewhere in the time the call covers; it is
    // taken to have happened near the end, as the processor was idle until then.
    private static let mostAfterWaking = 2700

    /// Runs the i860 for `count` instructions; a reset the board asked for is applied
    /// where it was asked. While the processor idles, the instructions are counted
    /// but not executed. Returns the instructions executed.
    @discardableResult
    public func run(instructions count: Int) -> Int {
        var count = count
        if idle {
            if board.activity == idleActivity && board.interruptRequest == idleInterrupt && !board.resetRequested {
                idleInstructions += count
                return 0
            }
            idle = false
            if count > Self.mostAfterWaking {
                idleInstructions += count - Self.mostAfterWaking
                count = Self.mostAfterWaking
            }
        }
        if kernelNeedsScreen, cpu[.dirbase] & 0x80 == 0 {
            kernelNeedsScreen = false
            kernelRefusesScreen = !board.describeScreenToKernel()
        }
        let before = board.activity
        var left = count
        while true {
            if board.resetRequested {
                board.resetRequested = false
                cpu.reset()
                kernelNeedsScreen = board.screen != .standard
            }
            guard left > 0, !cpu.isHalted else { break }
            left -= cpu.run(memory: &board, instructions: left)
        }
        guard board.activity == before, !cpu.isHalted else {
            quietCalls = 0
            return count - left
        }
        quietCalls += 1
        guard quietCalls >= quietNeeded else { return count - left }
        // Watch for the state to come round again within a short loop.
        let start = cpu
        for _ in 0..<Self.longestIdleLoop {
            cpu.cycle(memory: &board)
            guard board.activity == before else { break }
            if cpu.hasSameState(as: start) {
                idle = true
                idleActivity = before
                idleInterrupt = board.interruptRequest
                quietNeeded = 2
                return count - left
            }
        }
        quietCalls = 0
        quietNeeded = min(quietNeeded * 2, 64)
        return count - left
    }
}
