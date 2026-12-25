import EmulatorAudio
import NeXTKMS
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// Expected behaviour of the keyboard, mouse and sound monitor interface.
private func kmsROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

private func command(_ bus: inout NeXTBus, _ command: UInt8, _ data: UInt32) throws {
    try bus.writeByte(command, at: 0x0200_E003)
    try bus.writeLong(data, at: 0x0200_E004)
}

@Test(arguments: CPUModel.allCases) func kmsStatusAfterReset(model: CPUModel) throws {
    var bus = try NeXTBus(rom: kmsROM(), model: model)
    // The register the Rev 2.5 v66 ROM reads at $01008E66.
    #expect(try bus.readByte(at: 0x0200_E002) == 0)
    #expect(try bus.longRead(at: 0x0200_E000) == 0)
    try bus.writeByte(0xFF, at: 0x0200_E002)
    #expect(try bus.readByte(at: 0x0200_E002) == 0x03) // enable and loopback; the line is never busy
    try bus.writeByte(0xAB, at: 0x0200_E003)
    #expect(try bus.readByte(at: 0x0200_E003) == 0) // the command register is written only
    // Twelve bytes, once: what NeXT's kernel takes for the monitor's registers.
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_E00C) }
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0200_E010) }
}

@Test func kmsCommandsIgnoredUntilEnabled() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try command(&bus, 0xC5, 0xEF00_0000)
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
    #expect(bus.interruptLevel == 0)
}

// What the ROMs and the kernels send the keyboard with command $C5, and what comes back.
@Test func kmsDeviceWordsAndTheirAnswers() throws {
    var bus = try NeXTBus(rom: kmsROM(), machine: .cubeTurbo)
    try bus.writeLong(0x0000_0008, at: 0x0200_7800) // unmask keyboard/mouse interrupt
    try bus.writeLong(0x0000_0200, at: 0x0200_E000) // mon_reset
    // The address for the keyboard: nothing comes back, and the word says so.
    try command(&bus, 0xC5, 0xEF00_0000)
    #expect(try bus.readByte(at: 0x0200_E001) == 0xC0)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x08 == 0x08)
    #expect(bus.interruptLevel == 3)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x5000_0000)
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x08 == 0)
    // The lights, on and off (AlphaLockFeedback); unread, the second word overruns the first.
    try command(&bus, 0xC5, 0x0003_0000)
    try command(&bus, 0xC5, 0x0000_0000)
    #expect(try bus.readByte(at: 0x0200_E001) == 0xE0)
    try bus.writeByte(0x20, at: 0x0200_E001) // as evintr clears the overrun
    #expect(try bus.readByte(at: 0x0200_E001) == 0xC0)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x5000_0000)
    // A turbo board's kernel asks for the monitor's revision and takes bits 23 to 16.
    try command(&bus, 0xC5, 0xF000_0000)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x0001_0000)
    // No other word was seen sent: none is answered by guessing.
    #expect(throws: KMS.Unsupported.self) { try command(&bus, 0xC5, 0x1000_0000) }
    #expect(throws: KMS.Unsupported.self) { try command(&bus, 0xC5, 0xEF02_0000) }
    #expect(throws: KMS.Unsupported.self) { try command(&bus, 0xFF, 0xFFFF_FFFF) }
}

// km_reset: the kernel loops the line back and sends itself Command-Alternate-*.
@Test func kmsLoopbackBringsThePollWordBackIn() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeByte(0x03, at: 0x0200_E002) // enable + loopback
    try command(&bus, 0xC6, 0x1000_8031)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x1000_8031)
    #expect(throws: KMS.Unsupported.self) { try command(&bus, 0xC6, 0x1000_A825) }
    try command(&bus, 0x00, 0) // what km_reset sends after it
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
}

@Test func kmsSoundInIsTurnedOnAndOff() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeByte(0x02, at: 0x0200_E002)
    try command(&bus, 0x07, 0) // sound out off
    try command(&bus, 0x03, 0) // sound in off
    try command(&bus, 0x0B, 0) // sound in on: once it stopped the machine
    #expect(bus.soundInputRunning)
    try command(&bus, 0x03, 0)
    #expect(!bus.soundInputRunning)
}

// The sound box and a frame handed over directly only affect host audio.
@Test func kmsSoundBoxCommandsAreAccepted() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeByte(0x02, at: 0x0200_E002)
    try command(&bus, 0xC4, 0x0000_00FF) // the NeXTSTEP 3.3 kernel's first write of the pins
    for data: UInt32 in [0x1500_0000, 0x1100_0000, 0x1700_0000, 0x1000_0000] {
        try command(&bus, 0xC4, data)
    }
    try command(&bus, 0xC2, 0xC500_0000)
    try command(&bus, 0xC7, 0x1234_5678)
    #expect(try bus.longRead(at: 0x0200_E000) == 0x0000_0200)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    // The data register takes a long.
    #expect(throws: KMS.Unsupported.self) { try bus.writeByte(0x12, at: 0x0200_E004) }
}

@Test func kmsMirroredOn68040() throws {
    var bus = try NeXTBus(rom: kmsROM(), model: .m68040)
    try bus.writeByte(0x02, at: 0x0210_E002)
    #expect(try bus.readByte(at: 0x0200_E002) == 0x02)
}

// Key presses and releases, and the poll that carries them.
@Test func kmsHostKeyRecordsAndInterrupt() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.key(0x4A, down: true) // the line is not enabled: nothing is received
    #expect(try bus.longRead(at: 0x0200_E000) == 0)
    try bus.writeByte(0x02, at: 0x0200_E002)
    try command(&bus, 0xC6, 0x01FF_FFF6) // the ROM's list: keyboard 0 and mouse 1
    try bus.key(0x4A, down: true)
    #expect(try bus.longRead(at: 0x0200_E000) == 0x00C0_0200)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x08)
    #expect(bus.interruptLevel == 3)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x1000_804A) // keyboard, valid, key down
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    try bus.key(0x4A, down: false)
    try bus.key(0x2A, modifiers: 0xFF, down: true) // the unread word is overrun
    #expect(try bus.readByte(at: 0x0200_E001) == 0xE0)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x1000_FF2A)
    try bus.writeByte(0x20, at: 0x0200_E001)
    try bus.key(0x4A, modifiers: 0x02, down: false)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x1000_82CA) // left shift, key up
    try bus.key(0x58, down: true) // the Power key is not on this line
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
}

@Test func kmsHostKeyFollowsThePollList() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeByte(0x02, at: 0x0200_E002)
    try command(&bus, 0xC6, 0x2222_2220) // only address 2 is asked; the last nibble is no address
    try bus.key(0x39, down: true)
    bus.mouse(dx: 1, dy: 1, left: false, right: false)
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
    try command(&bus, 0xC6, 0xFFFF_FF0F) // the keyboard in the last place of the list
    try bus.key(0x39, down: false)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x1000_80B9)
    try command(&bus, 0xC6, 0x01FF_FFF1) // the kernel's list
    try bus.key(0x39, down: true)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x1000_8039)
}

// NeXT's documentation: Command-Command-~ gives the NMI, ~ with the right Command key the
// restart panel, and Command-Alternate-* resets. The kernel's nmi reads the word to tell
// the first two apart and clears the NMI with bit 4.
@Test func kmsKeyboardInterruptKeys() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x02, at: 0x0200_E002)
    for held: UInt8 in [0x18, 0x10] {
        try bus.key(0x26, modifiers: held, down: true)
        #expect(try bus.longRead(at: 0x0200_7000) == 0x8000_0008)
        #expect(bus.interruptLevel == 7)
        #expect(try bus.readByte(at: 0x0200_E001) == 0xD0)
        #expect(try bus.longRead(at: 0x0200_E008) == 0x1000_8026 | UInt32(held) << 8)
        try bus.writeByte(0x10, at: 0x0200_E001)
        #expect(try bus.readByte(at: 0x0200_E001) == 0)
        #expect(try bus.longRead(at: 0x0200_7000) == 0)
    }
    // With the left Command key alone, or on the key's release, it is a key like any other.
    for (held, down): (UInt8, Bool) in [(0x08, true), (0x00, true), (0x18, false)] {
        try bus.key(0x26, modifiers: held, down: down)
        #expect(try bus.longRead(at: 0x0200_7000) == 0x08)
        _ = try bus.longRead(at: 0x0200_E008)
    }
    #expect(throws: KMS.Unsupported.self) { try bus.key(0x25, modifiers: 0x28, down: true) }
    try bus.key(0x25, modifiers: 0x08, down: true)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x1000_8825)
}

// Mouse movement and buttons.
@Test func kmsMouseRecordsFollowThePollList() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x02, at: 0x0200_E002)
    bus.mouse(dx: 3, dy: -2, left: false, right: false) // address 1 is not asked yet
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
    try command(&bus, 0xC6, 0x01FF_FFF1) // NeXTSTEP's list: keyboard 0 and mouse 1
    bus.mouse(dx: 3, dy: -2, left: false, right: false)
    #expect(bus.kmsRecordPending)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x08)
    // Movement is reported negated in seven bits; a set button bit means "up".
    #expect(try bus.longRead(at: 0x0200_E008) == 0x0100_0000 | 2 << 9 | 0x100 | 0x7D << 1 | 1)
    #expect(!bus.kmsRecordPending)
    bus.mouse(dx: -100, dy: 100, left: true, right: false) // clamped to -63...64 before negation
    #expect(try bus.longRead(at: 0x0200_E008) == 0x0100_0000 | 0x40 << 9 | 0x100 | 63 << 1)
    bus.mouse(dx: 0, dy: 0, left: false, right: true)
    #expect(try bus.longRead(at: 0x0200_E008) == 0x0100_0001)
    try bus.key(0x4A, down: true) // the keyboard still answers at address 0
    #expect(try bus.longRead(at: 0x0200_E008) == 0x1000_804A)
}

@Test func machineQueuesInputUntilTheGuestReadsIt() throws {
    var rom = kmsROM()
    rom.replaceSubrange(0x100..<0x104, with: [0x60, 0xFE, 0x4E, 0x71]) // BRA.S to itself
    let machine = try NeXTMachine(rom: rom, model: .m68040)
    try machine.bus.writeByte(0x02, at: 0x0200_E002)
    try machine.bus.writeByte(0xC6, at: 0x0200_E003)
    try machine.bus.writeLong(0x01FF_FFF1, at: 0x0200_E004)
    machine.key(0x4A, down: true)
    machine.key(0x4A, down: false)
    machine.mouseButton(left: true, down: true)
    machine.mouseMove(dx: 100, dy: -50)
    try machine.run(instructions: 10)
    #expect(try machine.bus.longRead(at: 0x0200_E008) == 0x1000_804A) // one record at a time
    try machine.run(instructions: 10)
    #expect(try machine.bus.longRead(at: 0x0200_E008) == 0x1000_80CA)
    try machine.run(instructions: 10)
    #expect(try machine.bus.longRead(at: 0x0200_E008) == 0x0100_0100) // left button down
    // Movement follows key and button changes: 10 by -5 is multiplied by 10 in the guest.
    try machine.run(instructions: 10)
    #expect(try machine.bus.longRead(at: 0x0200_E008) == 0x0100_0000 | 5 << 9 | 0x100 | 0x76 << 1)
    try machine.run(instructions: 200_000)
    #expect(!machine.bus.kmsRecordPending) // nothing is left to send
}

// Measured in a booted NeXTSTEP 3.3 color station, December 20, 2026:
// raw KMS record -> actual pixel movement, independent of the compensation formula.
@Test func mouseStepsMatchMeasuredDiagonalMovement() {
    let observations = [(4, 0, 16, 0), (0, 4, 0, 16), (2, 2, 8, 8), (3, 1, 12, 4),
                        (2, 1, 4, 2), (3, 2, 18, 12), (3, 3, 24, 24), (4, 2, 32, 16),
                        (4, 3, 40, 30), (4, 4, 40, 40), (5, 3, 50, 30), (6, 6, 60, 60),
                        (1, 1, 1, 1), (7, 0, 70, 0), (5, 5, 50, 50)]
    for (rawX, rawY, movedX, movedY) in observations {
        for signX in [-1, 1] {
            for signY in [-1, 1] {
                let step = NeXTMachine.mouseStep(toward: movedX * signX, movedY * signY)
                #expect(step.dx == rawX * signX && step.dy == rawY * signY)
                #expect(step.dx * step.factor == movedX * signX)
                #expect(step.dy * step.factor == movedY * signY)
            }
        }
    }
}

@Test func mouseStepsNeverOvershoot() {
    func factor(_ dx: Int, _ dy: Int) -> Int {
        let size = abs(dx) + abs(dy)
        return size <= 2 ? 1 : size >= 7 ? 10 : (size - 2) * 2
    }
    for x in -140...140 {
        for y in stride(from: -90, through: 90, by: 3) {
            var remaining = (x: x, y: y), records = 0
            while remaining.x != 0 || remaining.y != 0 {
                let step = NeXTMachine.mouseStep(toward: remaining.x, remaining.y)
                #expect(step.factor == factor(step.dx, step.dy))
                #expect(abs(step.dx * step.factor) <= abs(remaining.x) && abs(step.dy * step.factor) <= abs(remaining.y))
                remaining.x -= step.dx * step.factor
                remaining.y -= step.dy * step.factor
                records += 1
                if records > 12 { Issue.record("\(x),\(y) needs more than 12 records"); break }
            }
        }
    }
}

// The sound output loop, its DMA request and the channel that answers it: the
// output loop's requests. $1F is the command NeXTSTEP 3.3 starts a sound with.
@Test(arguments: MachineType.allCases)
func kmsSoundOutputDrainsItsDMAChannel(board: MachineType) throws {
    var bus = try NeXTBus(rom: kmsROM(), machine: board)
    func advance(_ bus: inout NeXTBus, microseconds: Int) throws {
        for _ in 0..<bus.instructions(forMicroseconds: microseconds) { try bus.tick() }
    }
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x02, at: 0x0200_E002)
    try bus.writeLong(0x0400_1000, at: 0x0200_4040) // next
    try bus.writeLong(0x0400_2000, at: 0x0200_4044) // limit: one buffer of 4096 bytes
    try bus.writeLong(0x0001_0000, at: 0x0200_0040) // enable
    try command(&bus, 0x1F, 0) // sound out enable, samples doubled by repetition
    #expect(try bus.longRead(at: 0x0200_E000) == 0x0000_0200)
    try advance(&bus, microseconds: 2)
    #expect(try bus.longRead(at: 0x0200_E000) == 0x0000_0200)
    #expect(try bus.longRead(at: 0x0200_4040) == 0x0400_1100) // the first block of 256 bytes
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    // 1024 frames doubled, at 44.1 kHz, last 46,439 µs; the last block is fetched 2902 µs before.
    try advance(&bus, microseconds: 43_500)
    #expect(try bus.longRead(at: 0x0200_0040) == 0x0100_0000) // still enabled, not complete
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
    // With it the buffer is done: the DMA interrupt, and the underrun when all has been played.
    try advance(&bus, microseconds: 60)
    #expect(try bus.longRead(at: 0x0200_0040) == 0x0800_0000)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0080_0000)
    try advance(&bus, microseconds: 2900)
    #expect(try bus.longRead(at: 0x0200_0040) == 0x0800_0000)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0080_0100)
    #expect(try bus.longRead(at: 0x0200_E000) == 0x2000_0200) // underrun
    #expect(bus.interruptLevel == 6)
    // A chained buffer restarts the transfer on the next underrun retry (23 µs).
    try bus.writeLong(0x0400_3000, at: 0x0200_4040)
    try bus.writeLong(0x0400_3100, at: 0x0200_4044)
    try bus.writeLong(0x0009_0000, at: 0x0200_0040) // enable, clear complete
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0000_0100)
    try advance(&bus, microseconds: 110)
    #expect(try bus.longRead(at: 0x0200_4040) == 0x0400_3100)
    // The driver's stop: the command, then the underrun cleared with a 1.
    try command(&bus, 0x17, 0)
    #expect(try bus.readByte(at: 0x0200_E000) == 0x20)
    try bus.writeByte(0x20, at: 0x0200_E000)
    #expect(try bus.readByte(at: 0x0200_E000) == 0)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0080_0000) // that buffer's DMA interrupt
    try advance(&bus, microseconds: 30_000) // stopped: no further requests or interrupts
    #expect(try bus.longRead(at: 0x0200_E000) == 0x0000_0200)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0080_0000) // that buffer's DMA interrupt

    // Normal 44.1 kHz samples last half as long, and the stop command ends the loop.
    try bus.writeLong(0x0400_1000, at: 0x0200_4040)
    try bus.writeLong(0x0400_2000, at: 0x0200_4044)
    try bus.writeLong(0x0019_0000, at: 0x0200_0040)
    try command(&bus, 0x0F, 0)
    try advance(&bus, microseconds: 2)
    #expect(try bus.longRead(at: 0x0200_4040) == 0x0400_1100)
    // A block lasts 1451 µs: after 11,792 the ninth is fetched.
    try advance(&bus, microseconds: 11_790)
    #expect(try bus.longRead(at: 0x0200_4040) == 0x0400_1900)
    try command(&bus, 0x07, 0)
    try advance(&bus, microseconds: 30_000)
    #expect(try bus.longRead(at: 0x0200_0040) == 0x0100_0000)
    #expect(try bus.longRead(at: 0x0200_7000) == 0)
}

/// Loads 11 bits into the volume control logic: clock each in, then strobe.
private func setVolume(_ bus: inout NeXTBus, bits: UInt16, control: UInt8 = 0) throws {
    for bit in (0..<11).reversed() {
        let data: UInt8 = bits >> UInt16(bit) & 1 != 0 ? 0x02 : 0
        try command(&bus, 0xC4, UInt32(control | data) << 24)
        try command(&bus, 0xC4, UInt32(control | data | 0x04) << 24)
    }
    try command(&bus, 0xC4, UInt32(control | 0x01) << 24)
    try command(&bus, 0xC4, UInt32(control) << 24)
}

@Test(arguments: MachineType.allCases)
func kmsSoundOutputReachesTheSinkAsItWouldSound(board: MachineType) throws {
    var bus = try NeXTBus(rom: kmsROM(), machine: board)
    let sink = SoundBuffer()
    bus.soundSink = sink
    func play(_ frames: [(Int16, Int16)], command code: UInt8) throws -> [Int16] {
        for (index, frame) in frames.enumerated() {
            try bus.writeLong(UInt32(UInt16(bitPattern: frame.0)) << 16 | UInt32(UInt16(bitPattern: frame.1)),
                              at: 0x0400_1000 + UInt32(index * 4))
        }
        try bus.writeByte(0x02, at: 0x0200_E002)
        try bus.writeLong(0x0400_1000, at: 0x0200_4040)
        try bus.writeLong(0x0400_1000 + UInt32(frames.count * 4), at: 0x0200_4044)
        try bus.writeLong(0x0019_0000, at: 0x0200_0040)
        try command(&bus, code, 0)
        try bus.advance(instructions: bus.instructions(forMicroseconds: 5))
        try command(&bus, 0x07, 0)
        return sink.take(frames: 100)
    }
    let frames: [(Int16, Int16)] = [(10_000, -10_000), (-32_768, 32_767)]
    // 44.1 kHz frames as they are; 22.05 kHz ones twice, or with a silent frame after each.
    #expect(try play(frames, command: 0x0F) == [10_000, -10_000, -32_768, 32_767])
    #expect(try play(frames, command: 0x1F) == [10_000, -10_000, 10_000, -10_000, -32_768, 32_767, -32_768, 32_767])
    #expect(try play(frames, command: 0x3F) == [10_000, -10_000, 0, 0, -32_768, 32_767, 0, 0])
    // Left channel 20 dB down (attenuation 10), then the right one silent (43).
    try setVolume(&bus, bits: 0b111_01_001010)
    #expect(try play(frames, command: 0x0F) == [1_000, -10_000, -3_277, 32_767])
    try setVolume(&bus, bits: 0b111_10_101011)
    #expect(try play(frames, command: 0x0F) == [1_000, 0, -3_277, 0])
    // Fewer than eight bits clocked in before the load change nothing; step 0 on both restores.
    for _ in 0..<7 {
        try command(&bus, 0xC4, 0x0200_0000)
        try command(&bus, 0xC4, 0x0600_0000)
    }
    try command(&bus, 0xC4, 0x0100_0000)
    try command(&bus, 0xC4, 0)
    #expect(try play(frames, command: 0x0F) == [1_000, 0, -3_277, 0])
    try setVolume(&bus, bits: 0b111_11_000000)
    #expect(try play(frames, command: 0x0F) == [10_000, -10_000, -32_768, 32_767])
    // Bit $10 of the control logic mutes.
    try command(&bus, 0xC4, 0x1000_0000)
    #expect(try play(frames, command: 0x0F) == [0, 0, 0, 0])
    try command(&bus, 0xC4, 0)
    // A single analog sample is a frame of its own, while output is on.
    try command(&bus, 0x0F, 0)
    try command(&bus, 0xC7, 0x1234_F000)
    try command(&bus, 0x07, 0)
    try command(&bus, 0xC7, 0x1234_F000)
    #expect(sink.take(frames: 100) == [0x1234, -4096])
}
@Test(arguments: MachineType.allCases)
func soundBatchesMatchSingleTicks(board: MachineType) throws {
    func preparedBus(sink: SoundBuffer) throws -> NeXTBus {
        var bus = try NeXTBus(rom: kmsROM(), machine: board)
        bus.soundSink = sink
        for offset in stride(from: 0, to: 4096, by: 4) {
            try bus.writeLong(UInt32(offset) << 16 | UInt32(4096 - offset), at: 0x0400_1000 + UInt32(offset))
        }
        try bus.writeLong(.max, at: 0x0200_7800)
        try bus.writeByte(0x02, at: 0x0200_E002)
        try bus.writeLong(0x0400_1000, at: 0x0200_4040)
        try bus.writeLong(0x0400_2000, at: 0x0200_4044)
        try bus.writeLong(0x0001_0000, at: 0x0200_0040)
        try command(&bus, 0x1F, 0)
        return bus
    }
    let referenceSink = SoundBuffer(), batchedSink = SoundBuffer()
    var reference = try preparedBus(sink: referenceSink)
    var batched = try preparedBus(sink: batchedSink)
    var samples = 0
    // Multiples of four microseconds avoid instruction-budget rounding on either board.
    for microseconds in [4, 20, 23_180, 16, 4, 28, 23_180, 16, 4, 400] {
        let baselineBudget = microseconds * (NeXTBus.cpuFrequencyMHz(turbo: board.isTurbo)) / 4
        for _ in 0..<baselineBudget { try reference.tick() }
        try batched.advance(instructions: baselineBudget)
        let expected = referenceSink.take(frames: 4096)
        #expect(batchedSink.take(frames: 4096) == expected)
        samples += expected.count
        for address: UInt32 in [0x0200_4040, 0x0200_0040, 0x0200_7000, 0x0200_E000] {
            #expect(try batched.longRead(at: address) == reference.longRead(at: address))
        }
        #expect(batched.interruptLevel == reference.interruptLevel)
    }
    #expect(samples == 4096) // 1024 stereo frames, each repeated twice.
    #expect(try batched.longRead(at: 0x0200_0040) == 0x0800_0000)
    #expect(try batched.longRead(at: 0x0200_E000) == 0x2000_0200)
    #expect(batched.interruptLevel == 6)
}


@Test func soundBufferPlaysAfterALeadAndKeepsTheLatestSecond() {
    let buffer = SoundBuffer()
    var left = [Float](repeating: 1, count: 8), right = [Float](repeating: 1, count: 8)
    // A little that is still being added to waits; once the guest stops adding, it plays.
    buffer.append([16_384, -16_384, 8_192, -8_192])
    buffer.render(left: &left, right: &right, frames: 8)
    #expect(left == [Float](repeating: 0, count: 8) && buffer.pendingFrames == 2)
    buffer.render(left: &left, right: &right, frames: 8)
    #expect(Array(left[0..<3]) == [0.5, 0.25, 0] && Array(right[0..<3]) == [-0.5, -0.25, 0])
    #expect(buffer.pendingFrames == 0)
    // Enough for the lead plays at once; one output channel gets the two mixed.
    buffer.append([Int16](repeating: 16_384, count: SoundBuffer.rate / 10))
    buffer.render(left: &left, right: nil, frames: 8)
    #expect(left == [Float](repeating: 0.5, count: 8))
    buffer.isMuted = true
    buffer.render(left: &left, right: &right, frames: 8)
    #expect(left == [Float](repeating: 0, count: 8))
    // More than a second waiting: the oldest frames go.
    _ = buffer.take(frames: .max / 4)
    buffer.append((0..<SoundBuffer.rate * 2 + 4).map { Int16(truncatingIfNeeded: $0 / 2) })
    #expect(buffer.pendingFrames == SoundBuffer.rate)
    #expect(buffer.take(frames: 1) == [2, 2])
}

@Test func kmsRepeatedAnalogBatchesPreserveSamplesAndCopies() throws {
    var kms = KMS()
    var interrupts: UInt32 = 0
    let sink = SoundBuffer()
    kms.sink = sink
    try kms.writeByte(2, at: 2, interrupts: &interrupts)
    func send(_ kms: inout KMS, _ code: UInt8, _ value: UInt32 = 0) throws {
        try kms.writeByte(code, at: 3, interrupts: &interrupts)
        try kms.writeData(value, interrupts: &interrupts)
    }
    var expected: [Int16] = []
    for step in 0..<96 {
        let mode: UInt8 = [0x0F, 0x1F, 0x3F][step % 3]
        try send(&kms, mode)
        let left = Int16(truncatingIfNeeded: step * 997)
        let right = Int16(truncatingIfNeeded: -step * 313)
        try send(&kms, 0xC7, UInt32(UInt16(bitPattern: left)) << 16 | UInt32(UInt16(bitPattern: right)))
        expected += [left, right]
        if mode == 0x1F { expected += [left, right] }
        if mode == 0x3F { expected += [0, 0] }
    }
    #expect(sink.take(frames: 1000) == expected)
    var copy = kms
    let copySink = SoundBuffer()
    copy.sink = copySink
    try send(&kms, 0x0F)
    try send(&copy, 0x1F)
    try send(&kms, 0xC7, 0x7FFF_8000)
    try send(&copy, 0xC7, 0x1234_F000)
    #expect(sink.take(frames: 10) == [32767, -32768])
    #expect(copySink.take(frames: 10) == [0x1234, -4096, 0x1234, -4096])
    kms.reset()
    try kms.writeByte(2, at: 2, interrupts: &interrupts)
    try send(&kms, 0x0F)
    try send(&kms, 0xC7, 0x0001_FFFF)
    #expect(sink.take(frames: 10) == [1, -1])
}

@MainActor @Test func soundPlayerRunsOnlyWhileThereIsSomethingToPlay() throws {
    let buffer = SoundBuffer()
    let player = SoundPlayer(buffer: buffer)
    player.service(now: 0)
    #expect(!player.isRunning)
    buffer.append([Int16](repeating: 0, count: SoundBuffer.rate / 5 * 2)) // 0.2 s of silence
    player.service(now: 1)
    let deadline = Date().addingTimeInterval(5)
    while buffer.pendingFrames > 0, player.failure == nil, Date() < deadline { Thread.sleep(forTimeInterval: 0.02) }
    // A host without an audio output cannot play; nothing else is to be expected of it.
    guard player.failure == nil else { return }
    #expect(player.isRunning)
    #expect(buffer.pendingFrames == 0)
    // Three seconds with nothing to play, and the engine is paused again.
    player.service(now: 10)
    #expect(player.isRunning)
    player.service(now: 12)
    #expect(player.isRunning)
    player.service(now: 13.5)
    #expect(!player.isRunning)
    player.stop()
}
