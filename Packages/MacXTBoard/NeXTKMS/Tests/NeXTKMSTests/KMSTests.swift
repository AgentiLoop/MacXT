import Foundation
import Testing
import EmulatorAudio
import NeXTKMS

// The interface driven as NeXT's own software drives it (CLEANROOM_SPEC.md, Part 4): the
// kernel's mon_reset, mon_send, km_send, evinit, evintr, nmi and km_reset, its volume
// routines, the sound driver's start and stop, and the ROM's keyboard poll.

private struct TestDMA: SoundOutputDMA {
    var requests = 0
    mutating func soundOut(atMost most: Int, ram: [UInt8], interrupts: inout UInt32) -> Range<Int> {
        requests += 1
        return 0..<ram.count
    }
}

/// A board's side of the registers.
private struct Rig {
    var chip = KMS()
    var interrupts: UInt32 = 0
    let sink = SoundBuffer()

    init(revision: UInt8 = 0, enabled: Bool = true) throws {
        chip.sink = sink
        chip.revision = revision
        // mon_reset: the long $00000200 to the first four bytes.
        if enabled { for (lane, byte) in [UInt8(0), 0, 2, 0].enumerated() { try write(UInt32(lane), byte) } }
    }
    mutating func read(_ lane: UInt32) -> UInt8 { chip.readByte(at: lane, interrupts: &interrupts) }
    mutating func write(_ lane: UInt32, _ byte: UInt8) throws { try chip.writeByte(byte, at: lane, interrupts: &interrupts) }
    /// mon_send: the command byte, then the data long.
    mutating func send(_ command: UInt8, _ data: UInt32) throws {
        try write(3, command)
        try chip.writeData(data, interrupts: &interrupts)
    }
    /// The data register at offset 8, as a long.
    mutating func word() -> UInt32 { (8..<12).reduce(UInt32(0)) { $0 << 8 | UInt32(read(UInt32($1))) } }
    /// One frame handed over directly; what reaches the host.
    mutating func frame(_ left: Int16, _ right: Int16) throws -> [Int16] {
        try send(0xC7, UInt32(UInt16(bitPattern: left)) << 16 | UInt32(UInt16(bitPattern: right)))
        return sink.take(frames: 1)
    }
}

@Test func twelveRegisters() {
    #expect(KMS.register(0x0200_E000) == 0)
    #expect(KMS.register(0x0200_E00B) == 11)
    #expect(KMS.register(0x0200_E00C) == nil)
    #expect(KMS.register(0x0200_DFFF) == nil)
    #expect(KMS.register(0x0200_E010) == nil)
}

@Test func nothingIsSentWhileTheLineIsOff() throws {
    var rig = try Rig(enabled: false)
    try rig.send(0xC5, 0xEF00_0000)
    try rig.chip.key(0x4A, down: true, interrupts: &rig.interrupts)
    rig.chip.mouse(dx: 1, dy: 1, left: false, right: false, interrupts: &rig.interrupts)
    #expect(rig.read(1) == 0 && rig.interrupts == 0)
    // The line's enable and loopback bits are kept; its busy flags never show.
    try rig.write(2, 0xFF)
    #expect(rig.read(2) == 0x03)
    // The command register is written only.
    try rig.write(3, 0xC6)
    #expect(rig.read(3) == 0)
}

// evinit: the keyboard's address, its lights off, then the list of addresses to ask. km_send
// waits for bit 6 of byte 1 after each word; evintr reads the long at offset 8 and does
// nothing else to acknowledge it.
@Test func theKernelsKeyboardStart() throws {
    var rig = try Rig()
    try rig.send(0xC5, 0xEF00_0000)
    #expect(rig.read(1) == 0xC0)
    #expect(rig.interrupts == KMS.keyMouseIRQ)
    // "Nothing answered": bit 30, which makes evintr pass the word over, with bit 28, without
    // which it would send the address again.
    let answer = rig.word()
    #expect(answer & 0x5000_0000 == 0x5000_0000)
    #expect(rig.read(1) == 0 && rig.interrupts == 0)
    try rig.send(0xC5, 0)
    #expect(rig.word() == answer)
    try rig.send(0xC6, 0x01FF_FFF1)
    #expect(rig.read(1) == 0)
    // A key, and what process_kbd_event takes from it.
    try rig.chip.key(0x2D, modifiers: 0x0A, down: true, interrupts: &rig.interrupts)
    let key = rig.word()
    #expect(key >> 28 == 1)                     // NetBSD: the keyboard's words
    #expect(key >> 24 & 0x0F == 0)              // its address: even, so a keyboard
    #expect(key & 0x8000 != 0)                  // valid
    #expect(key >> 8 & 0x7F == 0x0A)            // the modifier keys held
    #expect(key & 0x80 == 0 && key & 0x7F == 0x2D)
    try rig.chip.key(0x2D, modifiers: 0, down: false, interrupts: &rig.interrupts)
    #expect(rig.word() & 0xFFFF == 0x80AD)
}

// process_mouse_event: bit 0 of the low byte is the left button, set while it is up, bit 0
// of the next the right one; above each, seven signed bits that are subtracted.
@Test func aMouseWordAsTheKernelTakesIt() throws {
    var rig = try Rig()
    try rig.send(0xC6, 0x01FF_FFF1)
    func decoded(_ word: UInt32) -> (dx: Int, dy: Int, left: Bool, right: Bool) {
        func seven(_ byte: UInt32) -> Int { let v = Int(byte >> 1 & 0x7F); return v & 0x40 != 0 ? v - 128 : v }
        return (-seven(word & 0xFF), -seven(word >> 8 & 0xFF), word & 1 == 0, word & 0x100 == 0)
    }
    for (dx, dy, left, right) in [(3, -2, false, false), (-17, 40, true, false), (0, 0, false, true), (63, -63, true, true)] {
        rig.chip.mouse(dx: dx, dy: dy, left: left, right: right, interrupts: &rig.interrupts)
        let word = rig.word()
        #expect(word >> 24 == 0x01)             // address 1: odd, so a mouse
        #expect(decoded(word) == (dx, dy, left, right))
    }
    // More than seven bits hold is cut off.
    rig.chip.mouse(dx: 500, dy: -500, left: false, right: false, interrupts: &rig.interrupts)
    #expect(decoded(rig.word()) == (64, -63, false, false))
}

// Boundary cases adapted from MacXT2's HostInputInterruptTests. The guest subtracts
// the signed seven-bit field, so host deltas span -63...64 before negation.
@Test(arguments: [
    (Int.min, UInt32(63)), (-65, 63), (-64, 63), (-63, 63),
    (-1, 1), (0, 0), (1, 127), (63, 65), (64, 64), (65, 64), (Int.max, 64)
] as [(Int, UInt32)], [UInt32(0x0101), 0x0100, 0x0001, 0x0000])
func mouseDeltaBoundariesPreserveButtons(delta: (Int, UInt32), releasedButtons: UInt32) throws {
    var rig = try Rig()
    try rig.send(0xC6, 0x01FF_FFF1)
    let left = releasedButtons & 1 == 0
    let right = releasedButtons & 0x100 == 0

    rig.chip.mouse(dx: delta.0, dy: 0, left: left, right: right, interrupts: &rig.interrupts)
    #expect(rig.chip.recordPending)
    #expect(rig.interrupts == KMS.keyMouseIRQ)
    #expect(rig.word() == 0x0100_0000 | releasedButtons | delta.1 << 1)
    #expect(!rig.chip.recordPending)
    #expect(rig.interrupts == 0)

    rig.chip.mouse(dx: 0, dy: delta.0, left: left, right: right, interrupts: &rig.interrupts)
    #expect(rig.chip.recordPending)
    #expect(rig.interrupts == KMS.keyMouseIRQ)
    #expect(rig.word() == 0x0100_0000 | releasedButtons | delta.1 << 9)
    #expect(!rig.chip.recordPending)
    #expect(rig.interrupts == 0)
    #expect(rig.chip.mouseWordsReadByGuest == 2)
    #expect(rig.chip.keyboardWordsReadByGuest == 0)
}

// The ROM writes its list before every look ($01FFFFF6) and clears an overrun with a 1 in
// bit 5; a device that is not on the list is not heard.
@Test func thePollListAndTheOverrun() throws {
    var rig = try Rig()
    try rig.send(0xC6, 0x0FFF_FFF6)             // the keyboard alone
    rig.chip.mouse(dx: 1, dy: 1, left: false, right: false, interrupts: &rig.interrupts)
    #expect(rig.read(1) == 0)
    try rig.send(0xC6, 0xFFFF_FFF1)             // nobody: the last nibble is not an address
    try rig.chip.key(0x4A, down: true, interrupts: &rig.interrupts)
    rig.chip.mouse(dx: 1, dy: 1, left: false, right: false, interrupts: &rig.interrupts)
    #expect(rig.read(1) == 0)
    try rig.send(0xC6, 0x01FF_FFF6)
    try rig.chip.key(0x4A, down: true, interrupts: &rig.interrupts)
    #expect(rig.chip.recordPending)
    try rig.chip.key(0x4A, down: false, interrupts: &rig.interrupts)
    #expect(rig.read(1) == 0xE0)
    try rig.write(1, 0xE0)                      // the ROM's "or 32" of what it read
    #expect(rig.read(1) == 0xC0)
    #expect(rig.word() == 0x1000_80CA)
    #expect(!rig.chip.recordPending)
}

// NeXT's documentation: Command-Command-~ generates an NMI, ~ with just the right Command
// key brings the restart panel. The kernel's nmi tells them apart by the word it reads, and
// clears the NMI with a 1 in bit 4.
@Test func theInterruptKeys() throws {
    var rig = try Rig()
    for held: UInt8 in [0x18, 0x10] {
        try rig.chip.key(0x26, modifiers: held, down: true, interrupts: &rig.interrupts)
        #expect(rig.interrupts == KMS.nmiIRQ | KMS.keyMouseIRQ)
        #expect(rig.read(1) == 0xD0)
        #expect(rig.word() >> 8 & 0x18 == UInt32(held))
        #expect(rig.interrupts == KMS.nmiIRQ)
        try rig.write(1, 0x10)
        #expect(rig.read(1) == 0 && rig.interrupts == 0)
    }
    // The left Command key alone, no Command key, or the key's release: a key like any other.
    for (held, down): (UInt8, Bool) in [(0x08, true), (0x00, true), (0x18, false)] {
        try rig.chip.key(0x26, modifiers: held, down: down, interrupts: &rig.interrupts)
        #expect(rig.interrupts == KMS.keyMouseIRQ)
        _ = rig.word()
    }
    // Command-Alternate-*, the keys at the lower left: the processor's reset, which is
    // refused. With the other Alternate key it is a key.
    #expect(throws: KMS.Unsupported.self) {
        try rig.chip.key(0x25, modifiers: 0x28, down: true, interrupts: &rig.interrupts)
    }
    try rig.chip.key(0x25, modifiers: 0x48, down: true, interrupts: &rig.interrupts)
    #expect(rig.word() == 0x1000_C825)
    // The Power key is not on this line.
    try rig.chip.key(0x58, down: true, interrupts: &rig.interrupts)
    #expect(rig.read(1) == 0)
}

// km_reset: with the line looped back the kernel sends the reset keys as a poll list, and
// they arrive as if the keyboard had sent them.
@Test func loopbackAndTheKernelsReset() throws {
    var rig = try Rig()
    try rig.write(2, rig.read(2) | 1)
    try rig.send(0xC6, 0x1000_8031)
    #expect(rig.word() == 0x1000_8031)
    #expect(throws: KMS.Unsupported.self) { try rig.send(0xC6, 0x1000_A825) }
    try rig.send(0, 0)
}

@Test func theMonitorsRevision() throws {
    for revision: UInt8 in [0, 1, 7] {
        var rig = try Rig(revision: revision)
        try rig.send(0xC5, 0xF000_0000)
        // The kernel: the long at offset 8, swapped, as a byte.
        #expect(UInt8(truncatingIfNeeded: rig.word() >> 16) == revision)
    }
}

@Test func whatNoGuestSendsIsRefused() throws {
    var rig = try Rig()
    for (command, data): (UInt8, UInt32) in [(0xFF, 0xFFFF_FFFF), (0xC5, 0x1000_0000), (0xC5, 0xEF02_0000), (0xC5, 0xF100_0000), (0xC3, 0), (0x01, 0)] {
        #expect(throws: KMS.Unsupported.self) { try rig.send(command, data) }
    }
    #expect(throws: KMS.Unsupported.self) { try rig.write(4, 0) }
    // Sound in and sound out off, as the kernel's sound device starts.
    try rig.send(0x03, 0)
    try rig.send(0x07, 0)
    try rig.send(0xC4, 0xFF)
}

// The sound driver: byte 0 bit 7 on and the underrun cleared with a 1 in bit 5, the command
// 7 with on (8) and "each frame twice" ($10); when the channel runs dry the underrun shows
// and interrupts, and the driver takes bit 7 away, sends the command without "on" and
// clears the underrun.
@Test func soundOutAsTheDriverRunsIt() throws {
    var rig = try Rig()
    var dma = TestDMA()
    try rig.write(0, rig.read(0) | 0x80)
    try rig.write(0, rig.read(0) | 0x20)
    #expect(rig.read(0) == 0x80)
    try rig.send(0x1F, 0)
    #expect(rig.chip.soundOutActive)
    var buffer: [UInt8] = [], expected: [Int16] = []
    for index in 0..<8 {
        // Left: the count; right: its complement.
        buffer += [0, UInt8(index), 0xFF, UInt8(255 - index)]
        let frame = [Int16(index), Int16(-1 - index)]
        expected += frame + frame
    }
    rig.chip.soundOutMicrosecond(dma: &dma, ram: buffer, interrupts: &rig.interrupts)
    #expect(dma.requests == 1)
    // Eight frames, each twice.
    #expect(rig.sink.take(frames: 100) == expected)
    // 16 frames at 44100 a second: the next buffer is wanted 362 microseconds on.
    #expect(rig.chip.soundOutQuietMicroseconds == 362)
    rig.chip.passSoundOut(quietMicroseconds: 361)
    rig.chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &rig.interrupts)
    #expect(dma.requests == 2)
    #expect(rig.read(0) == 0xA0)
    #expect(rig.interrupts == KMS.overrunIRQ)
    // mon_csr_and writes the byte back as it read it but for bit 7: the 1 in bit 5 clears
    // the underrun already. The command without "on" and mon_csr_or($20) follow.
    try rig.write(0, rig.read(0) & 0x7F)
    #expect(rig.read(0) == 0 && rig.interrupts == 0)
    try rig.send(0x17, 0)
    #expect(!rig.chip.soundOutActive)
    try rig.write(0, rig.read(0) | 0x20)
    #expect(rig.read(0) == 0 && rig.interrupts == 0)
    rig.chip.soundOutMicrosecond(dma: &dma, ram: buffer, interrupts: &rig.interrupts)
    #expect(dma.requests == 2)
}

@Test func soundRequestsRespectTimingAndUnderrun() throws {
    var rig = try Rig()
    var dma = TestDMA()
    try rig.send(0x0F, 0)
    rig.chip.soundOutMicrosecond(dma: &dma, ram: [0, 0, 0, 0], interrupts: &rig.interrupts)
    #expect(dma.requests == 1)
    #expect(rig.chip.soundOutQuietMicroseconds == 22)
    rig.chip.passSoundOut(quietMicroseconds: 21)
    rig.chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &rig.interrupts)
    #expect(dma.requests == 2)
    #expect(rig.interrupts == KMS.overrunIRQ)
    // MacXT policy: the smallest whole microsecond interval spanning one output frame.
    #expect(rig.chip.soundOutQuietMicroseconds == 23)
    rig.chip.reset()
    rig.chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &rig.interrupts)
    #expect(dma.requests == 2)
}

@Test(arguments: [UInt8(0x0F), 0x1F, 0x3F])
func soundRetryUsesOneOutputFrameAndRecovers(command: UInt8) throws {
    var rig = try Rig()
    var dma = TestDMA()
    try rig.send(command, 0)
    rig.chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &rig.interrupts)
    #expect(dma.requests == 1)
    let retry = rig.chip.soundOutQuietMicroseconds
    // Independent policy invariant, not a hardware-timing assertion.
    #expect((retry - 1) * 44100 < 1_000_000 && retry * 44100 >= 1_000_000)
    #expect(rig.read(0) & 0x20 != 0 && rig.interrupts == KMS.overrunIRQ)
    try rig.write(0, 0x20)
    rig.chip.passSoundOut(quietMicroseconds: retry - 2)
    rig.chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &rig.interrupts)
    #expect(dma.requests == 1 && rig.interrupts == 0)
    rig.chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &rig.interrupts)
    #expect(dma.requests == 2 && rig.interrupts == KMS.overrunIRQ)
    #expect(rig.chip.soundOutQuietMicroseconds == retry)
    try rig.write(0, 0x20)
    try rig.write(2, 0)
    rig.chip.passSoundOut(quietMicroseconds: retry - 1)
    rig.chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &rig.interrupts)
    #expect(dma.requests == 2 && rig.interrupts == 0)
    #expect(rig.chip.soundOutQuietMicroseconds == retry)
    try rig.write(2, 2)
    rig.chip.passSoundOut(quietMicroseconds: retry - 1)
    rig.chip.soundOutMicrosecond(dma: &dma, ram: [0, 1, 0, 2], interrupts: &rig.interrupts)
    #expect(dma.requests == 3 && rig.interrupts == 0)
    let frames = command & 0x10 == 0 ? 1 : 2
    #expect(rig.chip.soundOutQuietMicroseconds == frames * 1_000_000 / 44100)
    let expected: [Int16] = command == 0x0F ? [1, 2] : command == 0x1F ? [1, 2, 1, 2] : [1, 2, 0, 0]
    #expect(rig.sink.take(frames: 2) == expected)
    try rig.send(0x07, 0)
    rig.chip.passSoundOut(quietMicroseconds: retry)
    rig.chip.soundOutMicrosecond(dma: &dma, ram: [], interrupts: &rig.interrupts)
    #expect(dma.requests == 3)
}

/// The level a full-scale frame comes out at, in decibels below full scale, each channel.
private func levels(_ rig: inout Rig) throws -> [Double?] {
    try rig.frame(32767, 32767).map { $0 == 0 ? nil : (20 * log10(32767 / Double($0))).rounded() }
}

// The kernel's volume routine for an old monitor: eleven bits through the pins, most
// significant first — data on pin 1, taken as pin 2 rises — then a pulse on pin 0. Bits 10 to
// 8 are ones, bit 7 selects the right channel, bit 6 the left, the rest is 43 less the level.
@Test func theAttenuatorThroughThePins() throws {
    var rig = try Rig()
    try rig.send(0x0F, 0)
    func shift(_ word: UInt32, switches: UInt32 = 0) throws {
        try rig.send(0xC4, switches)
        for bit in stride(from: 10, through: 0, by: -1) {
            let data: UInt32 = word >> UInt32(bit) & 1 != 0 ? 0x0200_0000 : 0
            try rig.send(0xC4, switches | data)
            try rig.send(0xC4, switches | data | 0x0400_0000)
        }
        try rig.send(0xC4, switches)
        try rig.send(0xC4, switches | 0x0100_0000)
        try rig.send(0xC4, switches)
    }
    #expect(try levels(&rig) == [0, 0])
    try shift(0x7C0 | 5)                        // both channels, level 38
    #expect(try levels(&rig) == [10, 10])
    try shift(0x780 | 20)                       // the right channel alone
    #expect(try levels(&rig) == [10, 40])
    // NeXT Monitor ASIC 1162.00, sheet 11: coarse code 10 is infinite attenuation.
    for count: UInt32 in 40...43 {
        try shift(0x740 | count)
        #expect(try levels(&rig) == [nil, 40])
    }
    try shift(0x7C0 | 43)                       // level 0
    #expect(try levels(&rig) == [nil, nil])
    try shift(0x7C0)
    #expect(try levels(&rig) == [0, 0])
}

// For a newer monitor (revision not 0) the kernel sends the byte itself: $C0 with the count
// for both channels, or $80 with the right one's and $40 with the left one's.
@Test func theAttenuatorOfANewerMonitor() throws {
    var rig = try Rig(revision: 1)
    try rig.send(0x0F, 0)
    try rig.send(0xC2, (0xC0 | 3) << 24)
    #expect(try levels(&rig) == [6, 6])
    try rig.send(0xC2, (0x80 | 10) << 24)
    try rig.send(0xC2, (0x40 | 1) << 24)
    #expect(try levels(&rig) == [2, 20])
}

// The two switches the kernel keeps in the top byte of the pins: $10 the speaker off
// (Command-volume-down "turns the speaker off and on"), $08 the low-pass filter.
@Test func theSpeakerSwitch() throws {
    var rig = try Rig()
    try rig.send(0x0F, 0)
    try rig.send(0xC4, 0x1000_0000)
    #expect(try rig.frame(1000, -1000) == [0, 0])
    try rig.send(0xC4, 0)
    #expect(try rig.frame(1000, -1000) == [1000, -1000])
}

@Test func deemphasisIsTheCompactDiscCurve() throws {
    var rig = try Rig()
    try rig.send(0x0F, 0)           // sound out on
    try rig.send(0xC4, 0x0800_0000) // the filter in, the speaker on
    func play(_ sample: Int16) throws -> Int16 { try rig.frame(sample, sample)[0] }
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

// Sheet 11 of NeXT Monitor ASIC 1162.00; counts 44...63 are MacXT silence policy.
@Test func attenuationCoversEveryCountAndChannelSelection() throws {
    for select: UInt32 in [0, 0x40, 0x80, 0xC0] {
        var rig = try Rig(revision: 1)
        try rig.send(0x0F, 0)
        for count: UInt32 in 0..<64 {
            try rig.send(0xC2, (select | count) << 24)
            let gain = count < 40 ? pow(10.0, -Double(count) / 10.0) : 0.0
            let expected = [Int16(30000), -30000].enumerated().map { channel, input in
                let selected = select & (channel == 0 ? 0x40 : 0x80) != 0
                return Int16((Double(input) * (selected ? gain : 1)).rounded())
            }
            #expect(try rig.frame(30000, -30000) == expected)
        }
    }
}

@Test func deemphasisStateMatchesDocumentedRecurrence() throws {
    var rig = try Rig()
    try rig.send(0x0F, 0)
    let p = 2.0 * 44100 * 50e-6, z = 2.0 * 44100 * 15e-6
    let a = (1 + z) / (1 + p), b = (1 - z) / (1 + p), c = (p - 1) / (p + 1)
    var previousInput = [0.0, 0.0], previousOutput = [0.0, 0.0]
    var random: UInt32 = 17
    for frame in 0..<2048 {
        let filtering = frame % 97 < 80, muted = frame % 71 < 9
        try rig.send(0xC4, (filtering ? 0x0800_0000 : 0) | (muted ? 0x1000_0000 : 0))
        if frame == 1024 {
            try rig.send(0x07, 0)
            try rig.send(0x0F, 0)
            previousInput = [0, 0]
            previousOutput = [0, 0]
        }
        let inputs: [Int16] = (0..<2).map { _ in
            random = random &* 1664525 &+ 1013904223
            return Int16(bitPattern: UInt16(truncatingIfNeeded: random >> 16))
        }
        let actual = try rig.frame(inputs[0], inputs[1])
        for channel in 0..<2 {
            let input = Double(inputs[channel])
            var output = input
            if filtering {
                output = a * input + b * previousInput[channel] + c * previousOutput[channel]
                previousInput[channel] = input
                previousOutput[channel] = output
            }
            let expected = muted ? 0 : Int(max(-32768, min(32767, output.rounded())))
            #expect(abs(Int(actual[channel]) - expected) <= 1)
        }
    }
}
