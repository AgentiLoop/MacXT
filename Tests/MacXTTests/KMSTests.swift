import Foundation
import Testing
@testable import MacXT

// Expected behaviour from Previous src/kms.c (itomato mirror HEAD 3c34677).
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
    #expect(try bus.readLong(at: 0x0200_E000) == 0)
    try bus.writeByte(0xFF, at: 0x0200_E002)
    #expect(try bus.readByte(at: 0x0200_E002) == 0x03) // only KMS enable and loopback latch
    try bus.writeByte(0xAB, at: 0x0200_E003)
    #expect(try bus.readByte(at: 0x0200_E003) == 0) // command register is write-only
    try bus.writeLong(0x1234_5678, at: 0x0200_E00C)
    #expect(try bus.readLong(at: 0x0200_EFFC) == 0x1234_5678) // 16-byte alias
}

@Test func kmsCommandsIgnoredUntilEnabled() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try command(&bus, 0xC5, 0xFF00_0000)
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
    #expect(bus.interruptLevel == 0)
}

@Test func kmsKeyboardVersionAndNoResponse() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeLong(0x0000_0008, at: 0x0200_7800) // unmask keyboard/mouse interrupt
    try bus.writeByte(0x02, at: 0x0200_E002)
    // Read version of keyboard 0: command $F0 = read (bit 4), device command 7.
    try command(&bus, 0xC5, 0xF000_0000)
    #expect(try bus.readByte(at: 0x0200_E001) == 0xC0)
    #expect(try bus.readLong(at: 0x0200_7000) & 0x08 == 0x08)
    #expect(bus.interruptLevel == 3)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x2000_0101)
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
    #expect(try bus.readLong(at: 0x0200_7000) & 0x08 == 0)
    // Mouse version, then an unknown write command → no-response record.
    try command(&bus, 0xC5, 0xF100_0000)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x2000_0102)
    try command(&bus, 0xC5, 0x2000_0000)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x7000_0000)
    // A user poll sends the device record and then a no-response record: overrun.
    try command(&bus, 0xC5, 0x1000_0000)
    #expect(try bus.readByte(at: 0x0200_E001) == 0xE0)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x7000_0000)
    try bus.writeByte(0x20, at: 0x0200_E001) // clear overrun
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
}

@Test func kmsDisableAndResetCommandClearState() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeByte(0x02, at: 0x0200_E002)
    try command(&bus, 0xC5, 0x0F00_0000)
    #expect(try bus.readByte(at: 0x0200_E001) == 0xC0)
    try command(&bus, 0xFF, 0xFFFF_FFFF)
    #expect(try bus.readByte(at: 0x0200_E001) == 0)
    #expect(try bus.readByte(at: 0x0200_E002) == 0) // kms_reset clears transmit too
    try bus.writeByte(0x02, at: 0x0200_E002)
    try command(&bus, 0xC5, 0x0F00_0000)
    #expect(try bus.readByte(at: 0x0200_E001) == 0xC0)
    try bus.writeByte(0x00, at: 0x0200_E002) // dropping enable resets
    #expect(try bus.readLong(at: 0x0200_E000) == 0)
    #expect(try bus.readLong(at: 0x0200_7000) & 0x08 == 0)
}

@Test func kmsLoopbackDeliversRecordsAndNMI() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeByte(0x03, at: 0x0200_E002) // enable + loopback
    try command(&bus, 0xC6, 0x1000_0031)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x1000_0031)
    try command(&bus, 0xC6, 0x1000_8826) // backquote + left command
    #expect(try bus.readLong(at: 0x0200_7000) & 0x8000_0000 != 0)
    try command(&bus, 0x0F, 0) // sound-out underrun
    #expect(try bus.readByte(at: 0x0200_E000) == 0x20)
    #expect(try bus.readByte(at: 0x0200_E003) == 0x0F)
    try bus.writeByte(0x20, at: 0x0200_E000)
    #expect(try bus.readByte(at: 0x0200_E000) == 0)
}

@Test func kmsSoundTransfersAreUnsupported() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeByte(0x02, at: 0x0200_E002)
    try command(&bus, 0x07, 0) // sound-out disable is accepted
    #expect(throws: KMS.Unsupported.self) { try command(&bus, 0x0B, 0) } // sound-in enable
    try bus.writeByte(0x03, at: 0x0200_E002)
    #expect(throws: KMS.Unsupported.self) { try command(&bus, 0xC7, 0) } // looped-back CODEC in
}

// Previous src/snd.c 216–316: analog samples and volume control only affect host audio.
@Test func kmsAnalogOutAndVolumeControlAreAccepted() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeByte(0x02, at: 0x0200_E002)
    try command(&bus, 0xC4, 0x0000_00FF) // the NeXTSTEP 3.3 kernel's first volume access
    for data: UInt32 in [0x1500_0000, 0x1100_0000, 0x1700_0000, 0x1000_0000] {
        try command(&bus, 0xC4, data)
    }
    try command(&bus, 0xC7, 0x1234_5678)
    #expect(try bus.readLong(at: 0x0200_E000) == 0x0000_0200)
    #expect(try bus.readLong(at: 0x0200_E004) == 0x1234_5678)
    #expect(try bus.readLong(at: 0x0200_7000) == 0)
}

@Test func kmsMirroredOn68040() throws {
    var bus = try NeXTBus(rom: kmsROM(), model: .m68040)
    try bus.writeByte(0x02, at: 0x0210_E002)
    #expect(try bus.readByte(at: 0x0200_E002) == 0x02)
}

// Previous src/kms.c kms_keydown/kms_keyup/km_internal_poll.
@Test func kmsHostKeyRecordsAndInterrupt() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.key(0x4A, down: true) // interface still in reset: nothing is received
    #expect(try bus.readLong(at: 0x0200_E000) == 0)
    try bus.writeByte(0x02, at: 0x0200_E002)
    try bus.key(0x4A, down: true)
    #expect(try bus.readLong(at: 0x0200_E000) == 0x00C0_0200)
    #expect(try bus.readLong(at: 0x0200_7000) == 0x08)
    #expect(bus.interruptLevel == 3)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x1000_804A) // master, valid, key down
    #expect(try bus.readLong(at: 0x0200_E000) == 0x0000_0200)
    #expect(try bus.readLong(at: 0x0200_7000) == 0)
    try bus.key(0x4A, down: false)
    try bus.key(0x2A, modifiers: 0xFF, down: true) // unread record is overrun
    #expect(try bus.readByte(at: 0x0200_E001) == 0xE0)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x1000_FF2A)
    try bus.writeByte(0x20, at: 0x0200_E001)
    try bus.key(0x4A, modifiers: 0x02, down: false)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x1000_82CA) // left shift, key up
    try bus.key(0x58, down: true) // power key: not modeled
    #expect(try bus.readLong(at: 0x0200_E000) == 0x0000_0200)
}

@Test func kmsHostKeyFollowsPollMaskAndAddress() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeByte(0x02, at: 0x0200_E002)
    try command(&bus, 0xC6, 0x2222_2220) // only device 2 is polled
    try bus.key(0x39, down: true)
    #expect(try bus.readLong(at: 0x0200_E000) == 0x0000_0200)
    try command(&bus, 0xC5, 0x1000_0000) // user poll still returns the keyboard's record
    #expect(try bus.readLong(at: 0x0200_E008) & 0x7000_0000 == 0x7000_0000)
    try command(&bus, 0xC5, 0xEF02_0000) // move the keyboard to address 2
    _ = try bus.readLong(at: 0x0200_E008)
    try bus.writeByte(0x20, at: 0x0200_E001) // the poll responses overran each other
    try bus.key(0x39, down: true)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x1200_8039)
    try command(&bus, 0xC6, 0x1234_5670) // device 2 in a later slot; the low nibble is not a slot
    try bus.key(0x39, down: false)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x1200_80B9)
    try command(&bus, 0xC6, 0x1111_1112)
    try bus.key(0x39, down: true)
    #expect(try bus.readLong(at: 0x0200_E000) == 0x0000_0200)
}

@Test func kmsHostMagicKeys() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x02, at: 0x0200_E002)
    try bus.key(0x26, modifiers: 0x08, down: true) // backquote + left command
    #expect(try bus.readLong(at: 0x0200_7000) == 0x8000_0000)
    #expect(bus.interruptLevel == 7)
    #expect(try bus.readByte(at: 0x0200_E001) == 0) // not delivered as a key record
    #expect(throws: KMS.Unsupported.self) { try bus.key(0x25, modifiers: 0x28, down: true) }
}

// Previous src/kms.c kms_mouse_move/kms_mouse_button.
@Test func kmsMouseRecordsFollowThePollMask() throws {
    var bus = try NeXTBus(rom: kmsROM())
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x02, at: 0x0200_E002)
    bus.mouse(dx: 3, dy: -2, left: false, right: false) // address 1 is not polled yet
    #expect(try bus.readLong(at: 0x0200_E000) == 0x0000_0200)
    try command(&bus, 0xC6, 0x01FF_FFF1) // NeXTSTEP's mask: keyboard 0 and mouse 1
    bus.mouse(dx: 3, dy: -2, left: false, right: false)
    #expect(bus.keyboardMouseRecordPending)
    #expect(try bus.readLong(at: 0x0200_7000) == 0x08)
    // Movement is reported negated in seven bits; a set button bit means "up".
    #expect(try bus.readLong(at: 0x0200_E008) == 0x0100_0000 | 2 << 9 | 0x100 | 0x7D << 1 | 1)
    #expect(!bus.keyboardMouseRecordPending)
    bus.mouse(dx: -100, dy: 100, left: true, right: false) // limited to 63 a record
    #expect(try bus.readLong(at: 0x0200_E008) == 0x0100_0000 | 0x41 << 9 | 0x100 | 63 << 1)
    bus.mouse(dx: 0, dy: 0, left: false, right: true)
    #expect(try bus.readLong(at: 0x0200_E008) == 0x0100_0001)
    try bus.key(0x4A, down: true) // the keyboard still answers at address 0
    #expect(try bus.readLong(at: 0x0200_E008) == 0x1000_804A)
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
    #expect(try machine.bus.readLong(at: 0x0200_E008) == 0x1000_804A) // one record at a time
    try machine.run(instructions: 10)
    #expect(try machine.bus.readLong(at: 0x0200_E008) == 0x1000_80CA)
    try machine.run(instructions: 10)
    #expect(try machine.bus.readLong(at: 0x0200_E008) == 0x0100_0100) // left button down
    // Movement follows key and button changes: 10 by -5 is multiplied by 10 in the guest.
    try machine.run(instructions: 10)
    #expect(try machine.bus.readLong(at: 0x0200_E008) == 0x0100_0000 | 5 << 9 | 0x100 | 0x76 << 1)
    try machine.run(instructions: 200_000)
    #expect(!machine.bus.keyboardMouseRecordPending) // nothing is left to send
}

@Test func mouseStepsNeverOvershoot() {
    func factor(_ dx: Int, _ dy: Int) -> Int {
        let size = max(abs(dx), abs(dy)) + min(abs(dx), abs(dy)) / 2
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

// Previous snd.c SND_Out_Handler, kms.c kms_sndout_request and dma.c dma_sndout_*: the
// output loop without host audio. $1F is the command NeXTSTEP 3.3 starts a sound with.
@Test func kmsSoundOutputDrainsItsDMAChannel() throws {
    var bus = try NeXTBus(rom: kmsROM())
    func advance(_ bus: inout NeXTBus, microseconds: Int) throws {
        for _ in 0..<NeXTBus.instructions(forMicroseconds: microseconds) { try bus.tick() }
    }
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x02, at: 0x0200_E002)
    try bus.writeLong(0x0400_1000, at: 0x0200_4040) // next
    try bus.writeLong(0x0400_2000, at: 0x0200_4044) // limit: two requests of 2048 bytes
    try bus.writeLong(0x0001_0000, at: 0x0200_0040) // enable
    try command(&bus, 0x1F, 0) // sound out enable, samples doubled by repetition
    #expect(try bus.readLong(at: 0x0200_E000) == 0x0000_0200)
    try advance(&bus, microseconds: 2)
    #expect(try bus.readLong(at: 0x0200_E000) == 0x4000_0207) // request pending, command 7
    #expect(try bus.readLong(at: 0x0200_4040) == 0x0400_1800)
    #expect(try bus.readLong(at: 0x0200_7000) == 0)
    // 512 frames doubled, 23 µs each: the next request comes 23,552 µs later.
    try advance(&bus, microseconds: 23_540)
    #expect(try bus.readLong(at: 0x0200_4040) == 0x0400_1800)
    try advance(&bus, microseconds: 20)
    #expect(try bus.readLong(at: 0x0200_4040) == 0x0400_2000)
    #expect(try bus.readLong(at: 0x0200_0040) == 0x0100_0000) // still enabled, not complete
    // The third request finds the channel at its limit: DMA interrupt, then underrun.
    try advance(&bus, microseconds: 23_560)
    #expect(try bus.readLong(at: 0x0200_0040) == 0x0800_0000)
    #expect(try bus.readLong(at: 0x0200_7000) == 0x0080_0100)
    #expect(try bus.readLong(at: 0x0200_E000) == 0x6000_020F)
    #expect(bus.interruptLevel == 6)
    try bus.writeByte(0x20, at: 0x0200_E000) // the underrun cannot be cleared while active
    #expect(try bus.readByte(at: 0x0200_E000) == 0x60)
    // A chained buffer restarts the transfer on the next underrun retry (100 µs).
    try bus.writeLong(0x0400_3000, at: 0x0200_4040)
    try bus.writeLong(0x0400_3100, at: 0x0200_4044)
    try bus.writeLong(0x0009_0000, at: 0x0200_0040) // enable, clear complete
    #expect(try bus.readLong(at: 0x0200_7000) == 0x0000_0100)
    try advance(&bus, microseconds: 110)
    #expect(try bus.readLong(at: 0x0200_4040) == 0x0400_3100)
    try command(&bus, 0x07, 0) // sound out disable
    #expect(try bus.readByte(at: 0x0200_E000) == 0)
    try bus.writeByte(0x20, at: 0x0200_E000)
    #expect(try bus.readLong(at: 0x0200_7000) == 0)
    try advance(&bus, microseconds: 30_000) // stopped: no further requests or interrupts
    #expect(try bus.readLong(at: 0x0200_E000) == 0x0000_0207)
    #expect(try bus.readLong(at: 0x0200_7000) == 0)

    // Normal 44.1 kHz samples last half as long, and a KMS reset stops the loop.
    try bus.writeLong(0x0400_1000, at: 0x0200_4040)
    try bus.writeLong(0x0400_2000, at: 0x0200_4044)
    try bus.writeLong(0x0019_0000, at: 0x0200_0040)
    try command(&bus, 0x0F, 0)
    try advance(&bus, microseconds: 2)
    #expect(try bus.readLong(at: 0x0200_4040) == 0x0400_1800)
    try advance(&bus, microseconds: 11_790)
    #expect(try bus.readLong(at: 0x0200_4040) == 0x0400_2000)
    try command(&bus, 0xFF, 0xFFFF_FFFF)
    try advance(&bus, microseconds: 30_000)
    #expect(try bus.readLong(at: 0x0200_0040) == 0x0100_0000)
    #expect(try bus.readLong(at: 0x0200_7000) == 0)
}
