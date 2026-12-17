import Testing
import NeXTADB

@Test func adbDecodesOneLongRegisterPage() {
    #expect(ADB.contains(0x0220_8000))
    #expect(ADB.contains(0x0220_80FC))
    #expect(!ADB.contains(0x0220_8100))
    #expect(!ADB.contains(0x0220_7FFC))
    var adb = ADB(), interrupts: UInt32 = 0
    #expect(adb.longRead(0x04) == nil)
    #expect(adb.longRead(0x20) == nil) // control is write-only
    #expect(!adb.writeLong(1, register: 0x04, interrupts: &interrupts))
    #expect(adb.writeLong(0xFF, register: 0x38, interrupts: &interrupts))
    #expect(adb.longRead(0x38) == 0x7F)
    #expect(adb.writeLong(0x1234, register: 0x88, interrupts: &interrupts))
    #expect(adb.longRead(0x88) == 0x1234)
}

@Test func adbTransmitTimesOutAndRaisesMaskedInterrupt() {
    var adb = ADB(), interrupts: UInt32 = 0
    #expect(adb.writeLong(0x04, register: 0x20, interrupts: &interrupts)) // transmit, unmasked
    #expect(adb.longRead(0x28) == 0x04) // timeout: nothing answers
    #expect(adb.longRead(0x00) == 0x04) // access done
    #expect(interrupts == 0)
    #expect(adb.writeLong(0x04, register: 0x08, interrupts: &interrupts)) // unmask
    #expect(interrupts == ADB.interrupt)
    #expect(adb.writeLong(0x04, register: 0x00, interrupts: &interrupts)) // acknowledge
    #expect(adb.longRead(0x00) == 0)
    #expect(interrupts == 0)
}

@Test func adbBusResetAndSoftwareInterrupt() {
    var adb = ADB(), interrupts: UInt32 = 0
    #expect(adb.writeLong(0x08, register: 0x08, interrupts: &interrupts))
    #expect(adb.writeLong(0x08, register: 0x20, interrupts: &interrupts))
    #expect(adb.longRead(0x00) == 0x08)
    #expect(interrupts == ADB.interrupt)
    var other = ADB(), line: UInt32 = 0
    #expect(other.writeLong(0x01, register: 0x08, interrupts: &line))
    #expect(other.writeLong(0x01, register: 0x10, interrupts: &line)) // sets status bits
    #expect(line == ADB.interrupt)
}
