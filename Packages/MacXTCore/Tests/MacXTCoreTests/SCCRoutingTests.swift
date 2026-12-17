import Foundation
import Testing
@testable import MacXTCore

private let serialControl: UInt32 = 0x0201_8001
private let otherInterrupts: UInt32 = 0xA5A5_5A5A & ~SCC.interrupt

private func serialRegister(_ scc: inout SCC, _ register: UInt8, _ value: UInt8,
                            control: UInt32 = serialControl, interrupts: inout UInt32) throws {
    try scc.writeByte(register, at: control, interrupts: &interrupts)
    try scc.writeByte(value, at: control, interrupts: &interrupts)
}

@Test(arguments: [UInt32(0x0201_8000), UInt32(0x0201_8001)])
func serialWritesMirrorPendingInterrupts(control: UInt32) throws {
    var scc = SCC()
    var interrupts = otherInterrupts
    try serialRegister(&scc, 1, 0x02, control: control, interrupts: &interrupts)
    try scc.writeByte(0x41, at: control + 2, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
    try serialRegister(&scc, 9, 0x08, control: control, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts | SCC.interrupt)
    try serialRegister(&scc, 9, 0, control: control, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
    try serialRegister(&scc, 9, 0x08, control: control, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts | SCC.interrupt)
    try scc.writeByte(0x28, at: control, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
    try serialRegister(&scc, 8, 0x42, control: control, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts | SCC.interrupt)
    scc.reset(interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
}

@Test(arguments: [false, true])
func serialFailedWritesStillMirrorInterrupts(pending: Bool) throws {
    var scc = SCC()
    var interrupts = otherInterrupts
    try serialRegister(&scc, 1, 0x02, interrupts: &interrupts)
    try serialRegister(&scc, 9, 0x08, interrupts: &interrupts)
    if pending { try scc.writeByte(0x41, at: serialControl + 2, interrupts: &interrupts) }
    try scc.writeByte(1, at: serialControl, interrupts: &interrupts)
    // Deliberately stale board state verifies synchronization even on the throwing path.
    interrupts = otherInterrupts | (pending ? 0 : SCC.interrupt)
    #expect(throws: SCC.Unsupported.self) {
        try scc.writeByte(0x80, at: serialControl, interrupts: &interrupts)
    }
    #expect(interrupts == otherInterrupts | (pending ? SCC.interrupt : 0))
    try scc.writeByte(0x28, at: serialControl, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
}

@Test func serialClockAccessDoesNotMirrorInterrupts() throws {
    var scc = SCC()
    var interrupts = otherInterrupts | SCC.interrupt
    for offset: UInt32 in 4...7 {
        try scc.writeByte(UInt8(offset), at: 0x0201_8000 + offset, interrupts: &interrupts)
        #expect(scc.readByte(at: 0x0201_8007, interrupts: &interrupts) == UInt8(offset))
        #expect(interrupts == otherInterrupts | SCC.interrupt)
    }
    _ = scc.readByte(at: serialControl, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
}

@inline(never)
private func serialControlWrites(_ scc: inout SCC, rounds: Int) throws -> UInt64 {
    var interrupts = otherInterrupts
    var total: UInt64 = 0
    for _ in 0..<rounds {
        try serialRegister(&scc, 9, 0x08, interrupts: &interrupts)
        total &+= UInt64(interrupts)
        try serialRegister(&scc, 9, 0, interrupts: &interrupts)
        total &+= UInt64(interrupts)
    }
    return total
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCC_ROUTING_BENCHMARK"] == "1"))
func serialControlRoutingBenchmark() throws {
    for pending in [false, true] {
        var scc = SCC()
        var interrupts = otherInterrupts
        try serialRegister(&scc, 1, 0x02, interrupts: &interrupts)
        if pending { try scc.writeByte(0x41, at: serialControl + 2, interrupts: &interrupts) }
        let rounds = 1_000_000
        let expected = UInt64(rounds) * (UInt64(otherInterrupts) * 2 + (pending ? UInt64(SCC.interrupt) : 0))
        _ = try serialControlWrites(&scc, rounds: 10_000)
        var samples: [Double] = []
        for _ in 0..<7 {
            let start = ProcessInfo.processInfo.systemUptime
            let total = try serialControlWrites(&scc, rounds: rounds)
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            #expect(total == expected)
        }
        print("SCC control pending=\(pending) samples_ms \(samples) median_ms \(samples.sorted()[3]) checksum \(expected)")
    }
}
