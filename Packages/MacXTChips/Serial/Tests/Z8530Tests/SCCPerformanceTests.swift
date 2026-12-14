import Foundation
import Testing
import Z8530

private func loopbackChip() throws -> SCC {
    var chip = SCC()
    for channel in 0..<2 {
        for (register, value): (UInt8, UInt8) in [(1, 0x10), (14, 0x10)] {
            try chip.controlWrite(channel, register)
            try chip.controlWrite(channel, value)
        }
    }
    try chip.controlWrite(0, 9)
    try chip.controlWrite(0, 8)
    return chip
}

@Test func serialCopiesKeepIndependentRegistersAndPendingBytes() throws {
    var original = try loopbackChip()
    original.send(0, 0x12)
    original.send(1, 0x34)
    var copy = original
    copy.send(0, 0x56)
    copy.send(1, 0x78)
    #expect(original.dataRead(0) == 0x12)
    #expect(original.dataRead(1) == 0x34)
    #expect(copy.dataRead(0) == 0x56)
    #expect(copy.dataRead(1) == 0x78)
    copy.reset()
    original.send(1, 0xAB)
    copy.send(1, 0xCD)
    #expect(original.interruptRequest)
    #expect(!copy.interruptRequest)
    #expect(original.dataRead(1) == 0xAB)
    #expect(copy.dataRead(1) == 0x78)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCC_BENCHMARK"] == "1"))
func serialLoopbackBenchmark() throws {
    for sample in 0..<5 {
        var chip = try loopbackChip()
        var checksum = 0
        let start = ProcessInfo.processInfo.systemUptime
        for i in 0..<1_000_000 {
            let channel = i & 1
            chip.send(channel, UInt8(truncatingIfNeeded: i))
            checksum &+= Int(chip.dataRead(channel))
        }
        print("SCC BENCH \(sample): \(ProcessInfo.processInfo.systemUptime - start) s checksum \(checksum)")
        #expect(checksum == 127493856)
    }
}
