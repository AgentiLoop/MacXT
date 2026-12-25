import Foundation
import Testing
import Z8530

private func loopbackChip() throws -> SCC {
    var chip = SCC()
    for channel in 0..<2 {
        for (register, value): (UInt8, UInt8) in [(1, 0x10), (3, 0x01), (14, 0x10)] {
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
    #expect(original.dataRead(0) == 0x12 && original.dataRead(0) == 0)
    #expect(original.dataRead(1) == 0x34 && original.dataRead(1) == 0)
    #expect(copy.dataRead(0) == 0x12 && copy.dataRead(0) == 0x56)
    #expect(copy.dataRead(1) == 0x34 && copy.dataRead(1) == 0x78)
    copy.reset()
    original.send(1, 0xAB)
    copy.send(1, 0xCD)
    #expect(original.interruptRequest)
    #expect(!copy.interruptRequest)
    #expect(original.dataRead(1) == 0xAB)
    #expect(copy.dataRead(1) == 0)          // its receiver is off since the reset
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

@Test func serialCopiedChannelsKeepSelectionAndResetIndependent() throws {
    var original = try loopbackChip()
    original.send(0, 0x12)
    original.send(1, 0x34)
    try original.controlWrite(0, 12)
    var copy = original
    try copy.controlWrite(1, 0xA7)
    try original.controlWrite(0, 0x5C)
    for (channel, expected): (Int, UInt8) in [(0, 0x5C), (1, 0)] {
        try original.controlWrite(channel, 12)
        #expect(original.controlRead(channel) == expected)
    }
    for (channel, expected): (Int, UInt8) in [(0, 0), (1, 0xA7)] {
        try copy.controlWrite(channel, 12)
        #expect(copy.controlRead(channel) == expected)
    }
    try copy.controlWrite(0, 9)
    try copy.controlWrite(0, 0x88)
    #expect(copy.controlRead(0) & 1 == 0)
    #expect(copy.controlRead(1) & 1 == 1)
    #expect(original.controlRead(0) & 1 == 1)
    #expect(original.controlRead(1) & 1 == 1)
    #expect(copy.dataRead(1) == 0x34)
    #expect(!copy.interruptRequest)
    #expect(original.interruptRequest)
    #expect(original.dataRead(0) == 0x12)
    #expect(original.dataRead(1) == 0x34)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCC_COPY_BENCHMARK"] == "1"))
func serialCopyMutationBenchmark() throws {
    var original = try loopbackChip()
    original.send(0, 0x12)
    original.send(1, 0x34)
    for sample in -1..<7 {
        var checksum = 0
        let start = ProcessInfo.processInfo.systemUptime
        for i in 0..<200_000 {
            var copy = original
            let channel = i & 1
            copy.send(channel, UInt8(truncatingIfNeeded: i))
            checksum &+= Int(copy.dataRead(channel))
            checksum &+= Int(copy.dataRead(channel ^ 1))
            checksum &+= original.interruptRequest ? 1 : 0
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        #expect(checksum == 32693856)
        #expect(original.controlRead(0) & 1 == 1)
        #expect(original.controlRead(1) & 1 == 1)
        print("SCC COPY sample \(sample) seconds \(elapsed) checksum \(checksum)")
    }
}
