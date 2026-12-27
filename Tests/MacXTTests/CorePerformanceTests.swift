import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

/// Opt-in release measurements; no wall-clock threshold is a correctness assertion.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_CORE_BENCHMARK"] != nil))
func coreMemoryWriteThroughput() {
    var samples: [Double] = []
    for sample in 0..<7 {
        var checksum: UInt64 = 0
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<64 {
            for function in UInt32(0)..<4 {
                for old in UInt16(0)...255 {
                    for new in UInt16(0)...255 {
                        checksum &+= UInt64(BusMemory.combinedByte(old: UInt8(old), new: UInt8(new), function: function))
                    }
                }
            }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        #expect(checksum == 2_183_659_520)
        samples.append(elapsed)
        print("CORE BENCH memory-write sample \(sample): \(elapsed) s; checksum \(checksum)")
    }
    print("CORE BENCH memory-write median: \(samples.sorted()[samples.count / 2]) s")
}

@Test func coreInterruptLevelsMatchPriorityRules() {
    var board = BoardRegisters()
    let rules: [(UInt32, Int, Bool)] = [
        (0xC000_0000, 7, false), (0x2000_0000, 7, true),
        (0x3FFC_0000, 6, false), (0x0003_8000, 5, false),
        (0x0000_4000, 4, false), (0x0000_3FFC, 3, false),
        (2, 2, false), (1, 1, false)
    ]
    for enabled in [false, true] {
        board.systemControl2[2] = enabled ? 0x80 : 0
        for mask: UInt32 in [0, .max, 0x5555_5555, 0xAAAA_AAAA] {
            board.irqMask = mask
            for high in 0..<32 {
                for low in 0..<32 {
                    board.pendingInterruptBits = (1 << high) | (1 << low)
                    let pending = board.pendingInterruptBits & (mask | 0x0002_0000)
                    let expected: Int = rules.first(where: { pending & $0.0 != 0 && (!$0.2 || enabled) }).map { $0.1 } ?? 0
                    #expect(board.interruptLevel == expected)
                }
            }
        }
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_CORE_BENCHMARK"] != nil))
func coreInterruptThroughput() {
    var board = BoardRegisters()
    board.irqMask = .max
    var samples: [Double] = []
    for sample in 0..<7 {
        var checksum = 0
        let start = ProcessInfo.processInfo.systemUptime
        for i in 0..<16_777_216 {
            board.pendingInterruptBits = i & 15 == 0 ? UInt32(1) << (i >> 4 & 31) : 0
            checksum &+= board.interruptLevel
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        #expect(checksum > 0)
        samples.append(elapsed)
        print("CORE BENCH interrupts sample \(sample): \(elapsed) s; checksum \(checksum)")
    }
    print("CORE BENCH interrupts median: \(samples.sorted()[samples.count / 2]) s")
}
