import Testing
import NeXTADB

// The controller driven as NeXT's ROM and kernel drive it, with no device on the bus
// (CLEANROOM_SPEC.md, Part 4).

private let events: UInt32 = 0x00, mask: UInt32 = 0x08, configuration: UInt32 = 0x18, control: UInt32 = 0x20
private let status: UInt32 = 0x28, command: UInt32 = 0x30, bitCount: UInt32 = 0x38, data: UInt32 = 0x80, moreData: UInt32 = 0x88

@Test func nineRegisters() {
    for offset in [events, mask, configuration, control, status, command, bitCount, data, moreData] {
        #expect(ADB.register(0x0220_8000 + offset) == offset)
        #expect(ADB.register(0x0220_8000 + offset + 3) == offset)
    }
    for address: UInt32 in [0x0220_7FFC, 0x0220_8004, 0x0220_8010, 0x0220_8040, 0x0220_8084, 0x0220_808C, 0x0220_8100, 0x0220_0000] {
        #expect(ADB.register(address) == nil)
    }
}

// adb_initialize, as the ROM and the kernel have it: configuration and mask 0; the events
// written back to themselves; control 8, and a wait for bit 3 of the events, which is then
// cleared with an 8.
@Test func theBusReset() throws {
    var adb = ADB()
    try adb.writeLong(0, register: configuration)
    try adb.writeLong(0, register: mask)
    try adb.writeLong(adb.longRead(events), register: events)
    try adb.writeLong(8, register: control)
    #expect(adb.longRead(events) & 8 != 0)
    try adb.writeLong(8, register: events)
    #expect(adb.longRead(events) == 0)
}

// adb_talk to each address in turn, register 3: the command, a bit count of 0, control 4,
// a wait for bit 2 of the events, cleared with a 4; then bit 3 of the status says whether a
// device answered. None does.
@Test func nobodyAnswersATalk() throws {
    var adb = ADB()
    for address: UInt32 in 1...7 {
        try adb.writeLong(address << 4 | 0x0F, register: command)
        try adb.writeLong(0, register: bitCount)
        try adb.writeLong(4, register: control)
        #expect(adb.longRead(events) & 4 != 0)
        try adb.writeLong(4, register: events)
        #expect(adb.longRead(events) == 0)
        #expect(adb.longRead(status) & 0x08 == 0)
    }
}

// adb_listen sends data with the command; the poll routine and the watchdog write $10 to
// the control register and 3 or 0 to the configuration.
@Test func theRestOfWhatTheSoftwareWrites() throws {
    var adb = ADB()
    try adb.writeLong(0x2B, register: command)
    try adb.writeLong(0x1234_5678, register: data)
    try adb.writeLong(0x9ABC_DEF0, register: moreData)
    try adb.writeLong(8 << 3, register: bitCount)
    try adb.writeLong(4, register: control)
    #expect(adb.longRead(events) == 4)
    try adb.writeLong(adb.longRead(events), register: events)
    try adb.writeLong(0x10, register: control)
    try adb.writeLong(3, register: configuration)
    #expect(adb.longRead(events) == 0)
    // Nothing was received: no service request, not busy, no bits, no data.
    #expect(adb.longRead(status) == 0 && adb.longRead(bitCount) == 0)
    #expect(adb.longRead(data) == 0 && adb.longRead(moreData) == 0)
    // Reset and send together, as two events.
    try adb.writeLong(0x0C, register: control)
    #expect(adb.longRead(events) == 0x0C)
    try adb.writeLong(0x08, register: events)
    #expect(adb.longRead(events) == 0x04)
}

@Test func aControlBitNoSoftwareSetsIsRefused() {
    var adb = ADB()
    for value: UInt32 in [0x01, 0x02, 0x20, 0x80, 0x100, 0x8000_0000] {
        #expect(throws: ADB.Unsupported.self) { try adb.writeLong(value, register: control) }
    }
    #expect(adb.longRead(events) == 0)
}
