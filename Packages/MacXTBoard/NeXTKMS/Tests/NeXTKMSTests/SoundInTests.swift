import EmulatorAudio
import Testing
@testable import NeXTKMS

private final class Source: SoundSource, @unchecked Sendable {
    var log: [String] = [], next: UInt8 = 0
    func begin() { log.append("begin") }
    func end() { log.append("end") }
    func take(_ count: Int) -> [UInt8] { (0..<count).map { _ in next &+= 1; return next } }
}

private struct Room: SoundInputDMA {
    var left = Int.max, bytes: [UInt8] = []
    mutating func soundIn(_ new: [UInt8], ram: inout [UInt8], interrupts: inout UInt32) -> Int {
        let count = min(left, new.count)
        left -= count
        bytes += new.prefix(count)
        return count
    }
}

private struct Rig {
    var chip = KMS(), room = Room(), interrupts: UInt32 = 0, ram: [UInt8] = []
    let source = Source()
    init() throws {
        chip.source = source
        try chip.writeByte(2, at: 2, interrupts: &interrupts)
    }
    mutating func send(_ command: UInt8) throws {
        try chip.writeByte(command, at: 3, interrupts: &interrupts)
        try chip.writeData(0, interrupts: &interrupts)
    }
    mutating func pass(_ microseconds: Int) {
        for _ in 0..<microseconds { chip.soundInMicrosecond(dma: &room, ram: &ram, interrupts: &interrupts) }
    }
}

@Test func theCodecKeepsItsRate() throws {
    var rig = try Rig()
    rig.pass(5000)
    #expect(rig.room.bytes.isEmpty && !rig.chip.soundInActive)
    try rig.send(0x0B)
    #expect(rig.chip.soundInActive && rig.source.log == ["begin"] && rig.chip.soundInQuietMicroseconds == 1996)
    rig.pass(1995)
    #expect(rig.room.bytes.isEmpty)
    rig.pass(1)
    #expect(rig.room.bytes == Array(1...16))
    rig.pass(10_000_000 - 1996)
    #expect(rig.room.bytes.count == 80_128)             // 8012.82 a second, in whole blocks
    // Passed over in one go it is the same.
    var leaps = try Rig()
    try leaps.send(0x0B)
    var time = 0
    while true {
        let quiet = leaps.chip.soundInQuietMicroseconds
        guard time + quiet <= 10_000_000 else { break }
        leaps.chip.passSoundIn(quietMicroseconds: quiet - 1)
        leaps.pass(1)
        time += quiet
    }
    #expect(leaps.room.bytes == rig.room.bytes)
}

/// The driver's own way to end: it turns the enable off, waits for the report that its last buffer is
/// full and another block had no room, and stops.
@Test func soundThatHasNoRoomIsReported() throws {
    var rig = try Rig()
    try rig.chip.writeByte(0x08, at: 0, interrupts: &rig.interrupts)
    try rig.send(0x0B)
    rig.room.left = 40
    rig.pass(4000)
    #expect(rig.interrupts & KMS.overrunIRQ == 0 && rig.chip.readByte(at: 0, interrupts: &rig.interrupts) == 0x08)
    try rig.chip.writeByte(0, at: 0, interrupts: &rig.interrupts)
    rig.pass(2000)
    #expect(rig.room.bytes.count == 40 && rig.interrupts & KMS.overrunIRQ != 0)
    #expect(rig.chip.readByte(at: 0, interrupts: &rig.interrupts) == 0x02)
    try rig.chip.writeByte(0x02, at: 0, interrupts: &rig.interrupts)
    #expect(rig.interrupts & KMS.overrunIRQ == 0)
    try rig.send(0x03)
    try rig.send(0x03)
    #expect(rig.source.log == ["begin", "end"] && !rig.chip.soundInActive)
    // A reset of the machine lets go of the microphone.
    try rig.send(0x0B)
    rig.chip.reset()
    #expect(rig.source.log == ["begin", "end", "begin", "end"] && !rig.chip.soundInActive)
    // Without any source the guest records silence.
    var bare = try Rig()
    bare.chip.source = nil
    try bare.send(0x0B)
    bare.pass(1996)
    #expect(bare.room.bytes == [UInt8](repeating: 0xFF, count: 16))
}
