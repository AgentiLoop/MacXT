import Foundation
import Testing
@testable import MacXTMachine

private func interruptReference(status: UInt32, mask: UInt32, scr2: UInt8) -> Int {
    let pending = status & (mask | 0x0002_0000)
    let rules: [(UInt32, Int)] = [
        (0xC000_0000, 7), (scr2 & 0x80 == 0 ? 0 : 0x2000_0000, 7),
        (0x3FFC_0000, 6), (0x0003_8000, 5), (0x0000_4000, 4),
        (0x0000_3FFC, 3), (2, 2), (1, 1)
    ]
    return rules.first { pending & $0.0 != 0 }?.1 ?? 0
}

@Test func serialInterruptDoesNotDependOnTheMaskRegister() {
    for turbo in [false, true] {
        var board = BoardRegisters(turbo: turbo)
        board.irqMask = 0
        board.pendingInterruptBits = 0x0002_0000
        #expect(board.interruptLevel == 5)
        board.pendingInterruptBits = 0x0001_0000
        #expect(board.interruptLevel == 0)
    }
}

@Test func resetLeavesNoStaleDeviceInterrupts() {
    for turbo in [false, true] {
        var board = BoardRegisters(turbo: turbo)
        board.microseconds = 100
        board.pendingInterruptBits = .max
        board.irqMask = .max
        board.reset()
        #expect(board.pendingInterruptBits == 0)
        #expect(board.irqMask == 0)
        #expect(board.interruptLevel == 0)
    }
}

@Test func interruptPriorityMatchesOrderedRules() {
    for turbo in [false, true] {
        var board = BoardRegisters(turbo: turbo)
        for scr2 in [UInt8(0), 0x7F, 0x80, 0xFF] {
            board.systemControl2[2] = scr2
            for first in 0..<32 {
                for second in 0..<32 {
                    let status = UInt32(1) << first | UInt32(1) << second
                    for mask in [UInt32.max, UInt32(1) << first, ~(UInt32(1) << first), 0] {
                        board.pendingInterruptBits = status
                        board.irqMask = mask
                        #expect(board.interruptLevel == interruptReference(status: status, mask: mask, scr2: scr2))
                    }
                }
            }
        }
        var random: UInt32 = 0x1234_5678
        for _ in 0..<20_000 {
            random = random &* 1664525 &+ 1013904223
            board.pendingInterruptBits = random
            random = random &* 1664525 &+ 1013904223
            board.irqMask = random
            board.systemControl2[2] = UInt8(truncatingIfNeeded: random >> 16)
            #expect(board.interruptLevel == interruptReference(status: board.pendingInterruptBits,
                mask: board.irqMask, scr2: board.systemControl2[2]))
        }
    }
}

@inline(never)
private func decodeInterrupts(_ board: inout BoardRegisters, statuses: [UInt32], rounds: Int) -> Int {
    var total = 0
    for i in 0..<rounds {
        board.pendingInterruptBits = statuses[i & (statuses.count - 1)]
        total += board.interruptLevel
    }
    return total
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_INTERRUPT_BENCHMARK"] == "1"))
func interruptPriorityBenchmark() {
    let cases: [(String, [UInt32])] = [
        ("masked", [0, 1, 0x2000_0000, UInt32.max]),
        ("low", [0, 1, 2, 4, 0x2000, 0x4000, 0x8000, 0x10000]),
        ("mixed", (0..<32).map { UInt32(1) << $0 })
    ]
    let rounds = 1_048_576
    for (name, statuses) in cases {
        var board = BoardRegisters()
        board.irqMask = name == "masked" ? 0 : UInt32.max
        for scr2 in [UInt8(0), 0x80] {
            board.systemControl2[2] = scr2
            let expected = statuses.reduce(0) {
                $0 + interruptReference(status: $1, mask: board.irqMask, scr2: scr2)
            } * (rounds / statuses.count)
            _ = decodeInterrupts(&board, statuses: statuses, rounds: 4096)
            var samples: [Double] = []
            for _ in 0..<7 {
                let start = ProcessInfo.processInfo.systemUptime
                let total = decodeInterrupts(&board, statuses: statuses, rounds: rounds)
                samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
                #expect(total == expected)
            }
            print("interrupt \(name) scr2=\(scr2) samples_ms \(samples) median_ms \(samples.sorted()[3]) checksum \(expected)")
        }
    }
}
