import Foundation
import Testing
import NeXTSerial

private let serialControl: UInt32 = 0x0201_8001
private let otherInterrupts: UInt32 = 0xA5A5_5A5A & ~SerialPorts.interrupt

private func serialRegister(_ scc: inout SerialPorts, _ register: UInt8, _ value: UInt8,
                            control: UInt32 = serialControl, interrupts: inout UInt32) throws {
    try scc.writeByte(register, at: control, interrupts: &interrupts)
    try scc.writeByte(value, at: control, interrupts: &interrupts)
}

@Test(arguments: [UInt32(0x0201_8000), UInt32(0x0201_8001)])
func serialWritesMirrorPendingInterrupts(control: UInt32) throws {
    var scc = SerialPorts()
    var interrupts = otherInterrupts
    try serialRegister(&scc, 1, 0x02, control: control, interrupts: &interrupts)
    try scc.writeByte(0x41, at: control + 2, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
    try serialRegister(&scc, 9, 0x08, control: control, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts | SerialPorts.interrupt)
    try serialRegister(&scc, 9, 0, control: control, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
    try serialRegister(&scc, 9, 0x08, control: control, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts | SerialPorts.interrupt)
    try scc.writeByte(0x28, at: control, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
    try serialRegister(&scc, 8, 0x42, control: control, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts | SerialPorts.interrupt)
    scc.reset(interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
}

@Test(arguments: [false, true])
func serialFailedWritesStillMirrorInterrupts(pending: Bool) throws {
    var scc = SerialPorts()
    var interrupts = otherInterrupts
    try serialRegister(&scc, 1, 0x02, interrupts: &interrupts)
    try serialRegister(&scc, 9, 0x08, interrupts: &interrupts)
    if pending { try scc.writeByte(0x41, at: serialControl + 2, interrupts: &interrupts) }
    try scc.writeByte(1, at: serialControl, interrupts: &interrupts)
    // Deliberately stale board state verifies synchronization even on the throwing path.
    interrupts = otherInterrupts | (pending ? 0 : SerialPorts.interrupt)
    #expect(throws: SerialPorts.Unsupported.self) {
        try scc.writeByte(0x80, at: serialControl, interrupts: &interrupts)
    }
    #expect(interrupts == otherInterrupts | (pending ? SerialPorts.interrupt : 0))
    try scc.writeByte(0x28, at: serialControl, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
}

@Test func serialClockAccessDoesNotMirrorInterrupts() throws {
    var scc = SerialPorts()
    var interrupts = otherInterrupts | SerialPorts.interrupt
    for offset: UInt32 in 4...7 {
        try scc.writeByte(UInt8(offset), at: 0x0201_8000 + offset, interrupts: &interrupts)
        #expect(scc.readByte(at: 0x0201_8007, interrupts: &interrupts) == UInt8(offset))
        #expect(interrupts == otherInterrupts | SerialPorts.interrupt)
    }
    _ = scc.readByte(at: serialControl, interrupts: &interrupts)
    #expect(interrupts == otherInterrupts)
}

@inline(never)
private func serialControlWrites(_ scc: inout SerialPorts, rounds: Int) throws -> UInt64 {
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
        var scc = SerialPorts()
        var interrupts = otherInterrupts
        try serialRegister(&scc, 1, 0x02, interrupts: &interrupts)
        if pending { try scc.writeByte(0x41, at: serialControl + 2, interrupts: &interrupts) }
        let rounds = 1_000_000
        let expected = UInt64(rounds) * (UInt64(otherInterrupts) * 2 + (pending ? UInt64(SerialPorts.interrupt) : 0))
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

@Test func serialPortsAnswerInTheFirstEightBytesOfEveryHalfKilobyte() {
    for address: UInt32 in [0x0201_8000, 0x0201_8007, 0x0201_8200, 0x0201_9E07] {
        #expect(SerialPorts.contains(address))
    }
    for address: UInt32 in [0x0201_7FFF, 0x0201_8008, 0x0201_81FF, 0x0201_A000, 0x0201_A001, 0] {
        #expect(!SerialPorts.contains(address))
    }
}

@Test func serialTransmitRequestFollowsTheChipAndDMABytesMirrorTheInterrupt() throws {
    var ports = SerialPorts()
    var interrupts: UInt32 = 0
    #expect(!ports.transmitRequest)
    // As the ROM's test does: channel A, WR14 local loopback, WR1 DMA request on transmit.
    try serialRegister(&ports, 14, 0x10, interrupts: &interrupts)
    try serialRegister(&ports, 3, 0x01, interrupts: &interrupts)
    try serialRegister(&ports, 1, 0xC0, interrupts: &interrupts)
    #expect(ports.transmitRequest)
    try serialRegister(&ports, 9, 0x08, interrupts: &interrupts)
    try serialRegister(&ports, 1, 0xD0, interrupts: &interrupts)
    ports.transmitRequested(0x5A, interrupts: &interrupts)
    #expect(interrupts == SerialPorts.interrupt)
    #expect(ports.readByte(at: serialControl + 2, interrupts: &interrupts) == 0x5A)
    #expect(interrupts == 0)
    ports.transmitRequested(0x5B, interrupts: &interrupts)
    ports.reset(interrupts: &interrupts)
    #expect(interrupts == 0 && !ports.transmitRequest)
}
