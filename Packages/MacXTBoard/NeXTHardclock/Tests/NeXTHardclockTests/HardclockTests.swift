import Testing
import NeXTHardclock

// The timer driven as NeXT's ROM test and kernel drive it (CLEANROOM_SPEC.md, Part 4).

private struct Rig {
    var timer = Hardclock()
    var interrupts: UInt32 = 0x4000_0000    // another device's bit, which must be left alone
    var now: UInt64 = 5_000

    mutating func write(_ register: Int, _ value: UInt8) { timer.writeByte(value, register: register, now: now) }
    mutating func read(_ register: Int) -> UInt8 { timer.readByte(register, now: now, interrupts: &interrupts) }
    var count: UInt16 { mutating get { UInt16(read(0)) << 8 | UInt16(read(1)) } }
    var pending: Bool { interrupts & Hardclock.interrupt != 0 }
    /// Lets `microseconds` pass, a microsecond at a time, as the machine does.
    mutating func pass(_ microseconds: Int) {
        for _ in 0..<microseconds {
            now += 1
            timer.advance(now: now, interrupts: &interrupts)
        }
    }
}



@Test(arguments: [UInt16(0), 1, 7, 65535], [0, 9, 10, 11, 17, 24, 65_545, 131_083])
func batchedAdvanceMatchesMicrosecondSteps(reload: UInt16, elapsed: Int) {
    var stepped = Rig()
    stepped.write(1, 10)
    stepped.write(4, 0xC0)
    // The first expiry uses the loaded count; subsequent periods use the new latch.
    stepped.write(0, UInt8(reload >> 8))
    stepped.write(1, UInt8(truncatingIfNeeded: reload))
    var batched = stepped
    stepped.pass(elapsed)
    batched.now += UInt64(elapsed)
    batched.timer.advance(now: batched.now, interrupts: &batched.interrupts)
    #expect(batched.count == stepped.count)
    #expect(batched.timer.deadline == stepped.timer.deadline)
    #expect(batched.interrupts == stepped.interrupts)
    #expect(batched.read(4) == stepped.read(4))
    #expect(batched.interrupts == 0x4000_0000)
    // Acknowledging and advancing at the same time must not replay old expiries.
    batched.timer.advance(now: batched.now, interrupts: &batched.interrupts)
    #expect(!batched.pending)
    stepped.pass(1)
    batched.pass(1)
    #expect(batched.count == stepped.count)
    #expect(batched.timer.deadline == stepped.timer.deadline)
    #expect(batched.interrupts == stepped.interrupts)
}

@Test func aLargeAdvanceKeepsTheReloadPhase() {
    var rig = Rig()
    rig.write(1, 10)
    rig.write(4, 0xC0)
    rig.write(1, 7)
    rig.now += 1_000_000_000_003
    rig.timer.advance(now: rig.now, interrupts: &rig.interrupts)
    #expect(rig.pending && rig.count == 6)
    #expect(rig.timer.deadline == rig.now + 6)
    _ = rig.read(4)
    rig.pass(5)
    #expect(!rig.pending && rig.count == 1)
    rig.pass(1)
    #expect(rig.pending && rig.count == 7)
    #expect(rig.timer.deadline == rig.now + 7)
}

@Test func threeRegisters() {
    #expect(Hardclock.register(0x0201_6000) == 0)
    #expect(Hardclock.register(0x0201_6001) == 1)
    #expect(Hardclock.register(0x0201_6004) == 4)
    for address: UInt32 in [0x0201_5FFF, 0x0201_6002, 0x0201_6003, 0x0201_6005, 0x0201_6008, 0x0201_600C, 0x0201_7004] {
        #expect(Hardclock.register(address) == nil)
    }
}

// The ROM's first check (error code C2, "System timer can't be set"): for every value it
// writes the low byte, the high byte and the low byte again, then $40 to the control byte,
// and reads the two bytes back.
@Test func theROMSetsEveryCount() {
    var rig = Rig()
    rig.write(4, 0x80)
    rig.write(4, 0x00)
    for value in stride(from: 0, through: 0xFFFF, by: 257) + [1, 0x00FF, 0x0100, 0xFFFE] {
        rig.write(1, UInt8(value & 0xFF))
        rig.write(0, UInt8(value >> 8))
        rig.write(1, UInt8(value & 0xFF))
        rig.write(4, 0x40)
        #expect(rig.count == UInt16(value))
        rig.pass(3)                             // not enabled: it stands
        #expect(rig.count == UInt16(value))
    }
    #expect(!rig.pending && rig.timer.deadline == nil)
}

// The ROM's second check (C3, "System timer interrupt doesn't work"): 1000 in the count
// bytes, $C0, and within 1100 microseconds its interrupt routine must have run. The routine
// reads the control byte and writes 0 to it; the ROM then expects to read bit 7 clear.
@Test func theROMsInterrupt() {
    var rig = Rig()
    _ = rig.read(4)
    rig.write(4, 0x00)
    rig.write(1, 0xFF)
    rig.write(0, 0x03)
    rig.write(1, 0xE8)
    rig.write(4, 0xC0)
    #expect(rig.timer.deadline == rig.now + 1000)
    rig.pass(999)
    #expect(!rig.pending && rig.count == 1)
    rig.pass(1)
    #expect(rig.pending)
    #expect(rig.read(4) == 0x80)                // enabled; "update" does not read back
    #expect(!rig.pending && rig.interrupts == 0x4000_0000)
    rig.write(4, 0x00)
    #expect(rig.read(4) == 0 && rig.timer.deadline == nil)
    rig.pass(5_000)
    #expect(!rig.pending)
}

// The kernel's _set_timer: control 0; the count's low byte $FF, its high byte, its low byte;
// control $C0; then $FFFF into the count bytes for the turn after. The interrupt routine
// reads the control byte and nothing else.
@Test func theKernelsOneShot() {
    var rig = Rig()
    func set(_ microseconds: UInt16) {
        rig.write(4, 0x00)
        rig.write(1, 0xFF)
        rig.write(0, UInt8(microseconds >> 8))
        rig.write(1, UInt8(microseconds & 0xFF))
        rig.write(4, 0xC0)
        rig.write(1, 0xFF)
        rig.write(0, 0xFF)
    }
    set(500)
    rig.pass(499)
    #expect(!rig.pending)
    rig.pass(1)
    #expect(rig.pending)
    _ = rig.read(4)
    #expect(!rig.pending)
    // Left alone it goes round with what the count bytes hold: 65535 microseconds.
    #expect(rig.count == 0xFFFF)
    rig.pass(65_534)
    #expect(!rig.pending && rig.count == 1)
    rig.pass(1)
    #expect(rig.pending)
    // Set again before it is due, with the interrupt still standing: the new count runs,
    // and the interrupt stays until the routine has read the control byte.
    set(15_551)
    #expect(rig.pending && rig.timer.deadline == rig.now + 15_551)
    _ = rig.read(4)
    rig.pass(15_550)
    #expect(!rig.pending)
    rig.pass(1)
    #expect(rig.pending)
}

@Test func theCounterStandsWhileItIsNotEnabled() {
    var rig = Rig()
    rig.write(0, 0x01)
    rig.write(1, 0x00)
    rig.write(4, 0xC0)
    rig.pass(56)
    #expect(rig.count == 200)
    rig.write(4, 0x00)
    rig.pass(1_000)
    #expect(rig.count == 200 && !rig.pending)
    // Enabled again without "update" it goes on from where it stood.
    rig.write(4, 0x80)
    rig.pass(199)
    #expect(!rig.pending)
    rig.pass(1)
    #expect(rig.pending)
}

// Adapted from MacXT2's SystemTimerTests: a stopped counter does not catch up over one large
// advance, and a reset takes back a running counter's deadline.
@Test func aStoppedCounterDoesNotCatchUpAndResetCancelsTheDeadline() {
    var rig = Rig()
    rig.write(1, 10)
    rig.write(4, 0xC0)
    rig.now += 3
    rig.timer.advance(now: rig.now, interrupts: &rig.interrupts)
    rig.write(4, 0x00)
    #expect(rig.timer.deadline == nil)
    rig.now += 1_000_000
    rig.timer.advance(now: rig.now, interrupts: &rig.interrupts)
    #expect(!rig.pending && rig.count == 7)
    rig.write(4, 0x80)
    #expect(rig.timer.deadline == rig.now + 7)
    rig.now += 7
    rig.timer.advance(now: rig.now, interrupts: &rig.interrupts)
    #expect(rig.pending)
    _ = rig.read(4)
    rig.timer.reset()
    #expect(rig.timer.deadline == nil)
    rig.now += 1_000_000
    rig.timer.advance(now: rig.now, interrupts: &rig.interrupts)
    #expect(!rig.pending && rig.count == 0)
}

// A counter at 0 has nothing to count: enabled so, it raises nothing.
@Test func aCountOfZeroRaisesNothing() {
    var rig = Rig()
    rig.write(4, 0x80)
    rig.pass(70_000)
    #expect(!rig.pending && rig.timer.deadline == nil)
    rig.write(4, 0xC0)
    rig.pass(70_000)
    #expect(!rig.pending)
    // One turn, and 0 in the count bytes for the turn after: one interrupt.
    rig.write(1, 10)
    rig.write(4, 0xC0)
    rig.write(1, 0)
    rig.pass(10)
    #expect(rig.pending && rig.timer.deadline == nil)
    rig.timer.reset()
    #expect(rig.timer.deadline == nil)
    #expect(rig.count == 0)
}
