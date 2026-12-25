import Foundation
import Testing
import MC68HC68T1Clock

private func byte(_ value: UInt8, _ chip: inout RTCSerial) throws -> UInt8 {
    var result: UInt8 = 0
    for bit in (0..<8).reversed() {
        result = result << 1 | (try chip.exchange(value & (1 << bit) != 0) ? 1 : 0)
    }
    return result
}

private func write(_ address: UInt8, _ value: UInt8, _ chip: inout RTCSerial) throws {
    chip.resetInterface()
    _ = try byte(address | 0x80, &chip)
    _ = try byte(value, &chip)
}

private func registers(_ chip: inout RTCSerial) throws -> [UInt8] {
    chip.resetInterface()
    _ = try byte(0x20, &chip)
    return try (0..<7).map { _ in try byte(0, &chip) }
}

@Test func rtcRepeatedLatchInvalidation() throws {
    var chip = RTCSerial()
    chip.seconds = 0
    chip.reset()
    let epoch: [UInt8] = [0, 0, 0, 5, 1, 1, 0x70]
    for _ in 0..<3 {
        chip.startInterface()
        #expect(try registers(&chip) == epoch)
    }
    // A weekday write leaves the effective second unchanged but must not survive a latch.
    try write(0x23, 0xFF, &chip)
    #expect(try registers(&chip)[3] == 0xFF)
    chip.startInterface()
    #expect(try registers(&chip) == epoch)
    // The same midnight in 12-hour mode changes the encoding, not the instant.
    try write(0x22, 0x92, &chip)
    chip.startInterface()
    var twelve = epoch
    twelve[2] = 0x92
    #expect(try registers(&chip) == twelve)
    // Stopped writes are visible until restarted, even if restarting restores the same instant.
    try write(0x31, 0, &chip)
    try write(0x23, 1, &chip)
    chip.startInterface()
    #expect(try registers(&chip)[3] == 1)
    try write(0x31, 0x80, &chip)
    chip.startInterface()
    #expect(try registers(&chip) == twelve)
    // The machine's reset does not start a stopped clock, or lose what was written to it.
    try write(0x31, 0, &chip)
    try write(0x20, 0x59, &chip)
    chip.reset()
    var stopped = twelve
    stopped[0] = 0x59
    #expect(try registers(&chip) == stopped)
    try write(0x20, 0, &chip)
    try write(0x31, 0x80, &chip)
    chip.startInterface()
    #expect(try registers(&chip) == twelve)
    var copy = chip
    try write(0x22, 0, &copy)
    copy.startInterface()
    #expect(try registers(&copy) == epoch)
    chip.startInterface()
    #expect(try registers(&chip) == twelve)
}

@Test func rtcLatchTracksForwardBackwardAndPartialTransfers() throws {
    var chip = RTCSerial()
    for second in [0, 1, 59, 60, 3599, 3600, 86399, 86400, -1, -86400, 0] {
        chip.seconds = second
        chip.startInterface()
        var reference = RTCSerial()
        reference.seconds = second
        reference.reset()
        #expect(try registers(&chip) == registers(&reference))
        // A latch does not restart an in-flight read or replace its shifted byte.
        chip.resetInterface()
        _ = try byte(0x20, &chip)
        let first = try chip.exchange(false)
        chip.startInterface()
        var result: UInt8 = first ? 1 : 0
        for _ in 1..<8 { result = result << 1 | (try chip.exchange(false) ? 1 : 0) }
        #expect(try result == registers(&reference)[0])
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_RTC_LATCH_BENCHMARK"] == "1"))
func rtcLatchBenchmark() throws {
    let count = 131_072
    for step in [1, 64, count] {
        var samples: [Double] = []
        for sample in 0..<8 {
            var chip = RTCSerial()
            chip.seconds = 0
            chip.reset()
            let start = ProcessInfo.processInfo.systemUptime
            for i in 0..<count {
                chip.seconds = i / step
                chip.startInterface()
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            var reference = RTCSerial()
            reference.seconds = (count - 1) / step
            reference.reset()
            #expect(try registers(&chip) == registers(&reference))
            if sample != 0 { samples.append(elapsed) }
        }
        print("RTC latch repeats=\(step) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
    }
}
