import Foundation
import Testing
@testable import MacXT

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
