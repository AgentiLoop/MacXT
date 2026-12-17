import Testing
import EmulatorAudio
import NeXTKMS

private struct TestDMA: SoundOutputDMA {
    var requests = 0
    mutating func soundOut(ram: [UInt8], interrupts: inout UInt32) -> Range<Int> {
        requests += 1
        return 0..<ram.count
    }
}

@Test func keyboardRecordAcknowledgesOnlyItsInterrupt() throws {
    var chip = KMS()
    var interrupts: UInt32 = 0x4000_0000
    try chip.writeByte(2, at: 2, interrupts: &interrupts)
    try chip.key(0x4A, down: true, interrupts: &interrupts)
    #expect(chip.recordPending)
    #expect(interrupts == 0x4000_0008)
    let record = (8..<12).reduce(UInt32(0)) { $0 << 8 | UInt32(chip.readByte(at: UInt32($1), interrupts: &interrupts)) }
    #expect(record == 0x1000_804A)
    #expect(!chip.recordPending)
    #expect(interrupts == 0x4000_0000)
}

@Test func soundRequestsRespectTimingAndUnderrun() throws {
    var chip = KMS()
    var dma = TestDMA()
    var interrupts: UInt32 = 0
    try chip.writeByte(2, at: 2, interrupts: &interrupts)
    try chip.writeByte(0x0F, at: 3, interrupts: &interrupts)
    try chip.writeData(0, interrupts: &interrupts)
    chip.soundOutMicrosecond(dma: &dma, ram: [0, 0, 0, 0], interrupts: &interrupts)
    #expect(dma.requests == 1)
    #expect(chip.soundOutQuietMicroseconds == 22)
    chip.passSoundOut(quietMicroseconds: 21)
    chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &interrupts)
    #expect(dma.requests == 2)
    #expect(interrupts == KMS.soundOverrunInterrupt)
    #expect(chip.soundOutQuietMicroseconds == 100)
    chip.reset()
    chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &interrupts)
    #expect(dma.requests == 2)
}

@Test func commandBackquoteRaisesTheNMIAndTheRestartKeysAreRefused() throws {
    var chip = KMS()
    var interrupts: UInt32 = 0
    try chip.writeByte(2, at: 2, interrupts: &interrupts)
    for commands: UInt8 in [0x08, 0x10, 0x18] {
        interrupts = 0
        try chip.key(0x26, modifiers: commands, down: true, interrupts: &interrupts)
        #expect(interrupts == KMS.nmiInterrupt && !chip.recordPending)
    }
    // With Shift held too, on the release, or without a Command key it is an ordinary record.
    for (held, down): (UInt8, Bool) in [(0x0A, true), (0x08, false), (0x00, true)] {
        interrupts = 0
        try chip.key(0x26, modifiers: held, down: down, interrupts: &interrupts)
        #expect(interrupts == KMS.keyMouseInterrupt && chip.recordPending)
        _ = chip.readByte(at: 8, interrupts: &interrupts)
    }
    #expect(throws: KMS.Unsupported.self) {
        try chip.key(0x25, modifiers: 0x28, down: true, interrupts: &interrupts)
    }
    try chip.key(0x25, modifiers: 0x30, down: true, interrupts: &interrupts) // right Command: a key like any other
    #expect(chip.recordPending)
}

@Test func deemphasisIsTheCompactDiscCurve() throws {
    var chip = KMS()
    let sink = SoundBuffer()
    chip.sink = sink
    var interrupts: UInt32 = 0
    func send(_ command: UInt8, _ data: UInt32) throws {
        try chip.writeByte(command, at: 3, interrupts: &interrupts)
        try chip.writeData(data, interrupts: &interrupts)
    }
    try chip.writeByte(2, at: 2, interrupts: &interrupts)
    try send(0x0F, 0)           // sound out on
    try send(0xC4, 0x0800_0000) // de-emphasis on, not muted
    func play(_ sample: Int16) throws -> Int16 {
        let word = UInt32(UInt16(bitPattern: sample))
        try send(0xC7, word << 16 | word)
        return sink.take(frames: 1)[0]
    }
    // A step: the first sample by (1 + z) / (1 + p), z = 2·44100·15 µs and p = 2·44100·50 µs,
    // then settling at the input (gain 1 at DC).
    #expect(try play(16384) == 7035)
    var last: Int16 = 0
    for _ in 0..<200 { last = try play(16384) }
    #expect(last == 16384)
    // The highest frequency, alternating samples, comes out at 15/50 of its level.
    for _ in 0..<200 { _ = try play(-16384); last = try play(16384) }
    #expect(abs(Int(last) - 16384 * 15 / 50) <= 1)
}
