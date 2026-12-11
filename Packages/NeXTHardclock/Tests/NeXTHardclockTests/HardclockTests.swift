import Testing
import NeXTHardclock

@Test func hardclockDecodesItsRegistersEveryEightBytes() {
    #expect(Hardclock.register(0x0201_6000) == 0)
    #expect(Hardclock.register(0x0201_6001) == 1)
    #expect(Hardclock.register(0x0201_6004) == 4)
    #expect(Hardclock.register(0x0201_6002) == nil)
    #expect(Hardclock.register(0x0201_7FF8) == 0)
    #expect(Hardclock.register(0x0201_8000) == nil)
    #expect(Hardclock.register(0x0201_5FFF) == nil)
}

@Test func hardclockCountsDownInterruptsAndReloads() {
    var clock = Hardclock(), interrupts: UInt32 = 0
    clock.writeByte(0x00, register: 0, now: 0, interrupts: &interrupts)
    clock.writeByte(0x10, register: 1, now: 0, interrupts: &interrupts)
    clock.writeByte(0xC0, register: 4, now: 100, interrupts: &interrupts) // enable + load
    #expect(clock.deadline == 116)
    #expect(clock.readByte(0, now: 104, interrupts: &interrupts) == 0)
    #expect(clock.readByte(1, now: 104, interrupts: &interrupts) == 12)
    #expect(clock.readByte(1, now: 104, interrupts: &interrupts) == 12) // reads leave the count alone
    clock.advance(now: 115, interrupts: &interrupts)
    #expect(interrupts == 0)
    clock.advance(now: 116, interrupts: &interrupts)
    #expect(interrupts == Hardclock.interrupt)
    #expect(clock.deadline == 132)
    #expect(clock.readByte(4, now: 117, interrupts: &interrupts) == 0x80) // load is not stored
    #expect(interrupts == 0) // reading the CSR releases the interrupt
}

@Test func hardclockDisableKeepsRemainingCountAndResetKeepsLatch() {
    var clock = Hardclock(), interrupts: UInt32 = 0
    clock.writeByte(0x10, register: 1, now: 0, interrupts: &interrupts)
    clock.writeByte(0xC0, register: 4, now: 0, interrupts: &interrupts)
    clock.writeByte(0x00, register: 4, now: 4, interrupts: &interrupts)
    #expect(clock.deadline == nil)
    #expect(clock.readByte(1, now: 50, interrupts: &interrupts) == 12)
    clock.reset()
    #expect(clock.readByte(0, now: 60, interrupts: &interrupts) == 0xFF)
    #expect(clock.readByte(1, now: 60, interrupts: &interrupts) == 0xFF)
    clock.writeByte(0xC0, register: 4, now: 60, interrupts: &interrupts)
    #expect(clock.deadline == 76) // the latch survived reset
}
