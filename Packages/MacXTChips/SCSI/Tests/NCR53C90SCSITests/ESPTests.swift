import Foundation
import Testing
import SCSITargetKit
import NCR53C90SCSI

/// The chip with a disk of 512-byte blocks at ID 0, driven the way the guests were seen to.
private struct Rig {
    var chip: ESP
    var interrupts: UInt32 = 0

    init(image: Data = Data((0..<2048).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })) throws {
        chip = ESP(targets: [0: try SCSITarget(image: image, medium: .disk)])
        try write(0x20, 0x20)      // the board passes the chip's interrupt on
        try write(8, 7)            // the chip is ID 7
    }
    init(chip: ESP) { self.chip = chip }

    mutating func read(_ register: UInt32) throws -> UInt8 {
        try chip.readByte(at: 0x0201_4000 + register, interrupts: &interrupts)
    }
    mutating func write(_ register: UInt32, _ value: UInt8) throws {
        try chip.writeByte(value, at: 0x0201_4000 + register, interrupts: &interrupts)
    }
    /// The three reads of an interrupt, in the kernel's order: status, sequence step, interrupt.
    mutating func cause() throws -> (status: UInt8, step: UInt8, interrupt: UInt8) {
        let status = try read(4), step = try read(6)
        return (status, step, try read(5))
    }
    /// Flush, destination, IDENTIFY and the command's bytes, select with ATN.
    mutating func select(_ cdb: [UInt8], id: UInt8 = 0, identify: UInt8 = 0x80) throws {
        try write(3, 0x01)
        try write(4, id)
        try write(2, identify)
        for byte in cdb { try write(2, byte) }
        try write(3, 0x42)
    }
    mutating func count(_ bytes: Int) throws {
        try write(0, UInt8(truncatingIfNeeded: bytes))
        try write(1, UInt8(truncatingIfNeeded: bytes >> 8))
    }
    /// What the DMA channel does in its turn while a transfer from the target executes.
    mutating func receive(atMost limit: Int = .max) -> [UInt8] {
        var bytes: [UInt8] = []
        while bytes.count < limit, let byte = chip.dmaIn() { bytes.append(byte) }
        chip.dmaPassed(interrupts: &interrupts)
        return bytes
    }
    /// Status and message bytes, then message accepted: the end of every command.
    mutating func finish() throws -> UInt8 {
        try write(3, 0x01)
        try write(3, 0x11)
        #expect(try cause() == (0x87 | (try read(4) & 0x10), 0, 0x08))
        #expect(try read(7) == 2)
        let status = try read(2)
        #expect(try read(2) == 0)                       // COMMAND COMPLETE
        try write(3, 0x12)
        #expect(try read(4) & 0x87 == 0x80)             // interrupt; the bus is free
        #expect(try read(5) == 0x20)
        #expect(interrupts == 0)
        return status
    }
}

private func == (a: (status: UInt8, step: UInt8, interrupt: UInt8), b: (UInt8, UInt8, UInt8)) -> Bool {
    a.status == b.0 && a.step == b.1 && a.interrupt == b.2
}

@Test func espRegistersAreSixteenAndTheBoardsTwo() {
    #expect(ESP.register(0x0201_4000) == 0)
    #expect(ESP.register(0x0201_400F) == 15)
    #expect(ESP.register(0x0201_4010) == nil)
    #expect(ESP.register(0x0201_4020) == 0x20)
    #expect(ESP.register(0x0201_4021) == 0x21)
    #expect(ESP.register(0x0201_4022) == nil)
    #expect(ESP.register(0x0201_4040) == nil)
    #expect(ESP.register(0x0201_3FFF) == nil)
    var chip = ESP(), interrupts: UInt32 = 0
    #expect(throws: ESP.BusError.self) { try chip.readByte(at: 0x0201_4100, interrupts: &interrupts) }
    #expect(throws: ESP.BusError.self) { try chip.writeByte(0, at: 0x0201_4010, interrupts: &interrupts) }
}

/// The SCSI part of the ROM's power-on test, write for write (Rev 2.5 v66 and Rev 3.3 v74 do
/// the same): NeXT's system test codes 61 to 68.
@Test func espPassesTheROMsChipTest() throws {
    var rig = Rig(chip: ESP())
    try rig.write(0x20, 0x82)
    try rig.write(0x20, 0x80)
    try rig.write(3, 0x02)
    try rig.write(3, 0x00)
    for byte: UInt8 in 0..<5 { try rig.write(2, byte) }
    #expect(try rig.read(7) == 5)                       // 61: the count of what was loaded
    #expect(try rig.read(2) == 0)                       // 62: and the bytes, oldest first
    #expect(try rig.read(2) == 1)
    #expect(try rig.read(7) == 3)                       // 63
    try rig.write(0x20, 0x82)
    try rig.write(0x20, 0x80)
    try rig.write(3, 0x02)
    try rig.write(3, 0x00)
    try rig.write(3, 0x01)
    #expect(try rig.read(7) == 0)                       // 64: flush
    for pattern: UInt8 in [0x55, 0xAA] {                // 65, 66: a DMA NOP loads the counter
        try rig.write(0, pattern)
        try rig.write(1, pattern)
        try rig.write(3, 0x80)
        #expect(try rig.read(1) == pattern)
        #expect(try rig.read(0) == pattern)
    }
    for value in 0...255 {                              // 67: configuration 1 gives back any byte
        try rig.write(8, UInt8(value))
        #expect(try rig.read(8) == UInt8(value))
    }
    try rig.write(8, 0)
    #expect(try rig.read(5) == 0)
    try rig.write(3, 0xFF)                              // 68: an illegal command interrupts
    #expect(try rig.read(5) == 0x40)
    #expect(try rig.read(3) == 0)
    try rig.write(0x0B, 0x0F)                           // configuration 2 is there: a 53C90A
    #expect(try rig.read(0x0B) == 0x0F)
}

@Test func espFIFOHoldsSixteenAndTheSeventeenthReplacesTheLast() throws {
    var rig = try Rig()
    for value: UInt8 in 1...16 { try rig.write(2, value) }
    #expect(try rig.read(7) == 16)
    #expect(try rig.read(4) & 0x40 == 0)
    try rig.write(2, 99)
    #expect(try rig.read(7) == 16)
    #expect(try rig.read(4) & 0x40 != 0)                // gross error, and no interrupt for it
    #expect(try rig.read(4) & 0x80 == 0)
    for value: UInt8 in 1...15 { #expect(try rig.read(2) == value) }
    #expect(try rig.read(2) == 99)
    #expect(try rig.read(2) == 0)                       // empty
    #expect(try rig.read(7) == 0)
    // Gross error goes when an asserted interrupt is read, not before.
    #expect(try rig.read(5) == 0)
    #expect(try rig.read(4) & 0x40 != 0)
    try rig.write(3, 0x10)                              // an initiator's command off the bus
    #expect(try rig.read(4) == 0xC0)
    #expect(try rig.read(5) == 0x40)
    #expect(try rig.read(4) == 0)
}

/// A selection nobody answers: the register value times 8192 clocks of 5 MHz.
@Test func espSelectionOfAnAbsentTargetTimesOut() throws {
    for (register, id): (UInt8, UInt8) in [(0x99, 3), (1, 5), (2, 7)] {   // ID 7 is the chip's own
        var rig = try Rig()
        try rig.write(5, register)
        try rig.select([0x12, 0, 0, 0, 0x42, 0], id: id)
        let microseconds = Int(register) * 8192 / 5
        #expect(rig.chip.selectionRemaining == microseconds)
        try rig.write(5, 0xFF)                          // a selection under way keeps its time
        for _ in 1..<microseconds { rig.chip.advanceMicrosecond(interrupts: &rig.interrupts) }
        #expect(try rig.read(4) == 0 && rig.interrupts == 0)
        rig.chip.advanceMicrosecond(interrupts: &rig.interrupts)
        #expect(rig.interrupts == ESP.interrupt)
        #expect(try rig.cause() == (0x80, 0, 0x20))     // disconnect, step 0, the bus free
        #expect(try rig.read(7) == 7)                   // what was loaded is still in the FIFO
        #expect(rig.chip.selectionRemaining == 0)
    }
    // 153 is 250 ms, the figure the manual gives for the register.
    #expect(0x99 * 8192 / 5 == 250_675)
    var rig = try Rig()
    try rig.select([0, 0, 0, 0, 0, 0], id: 4)           // time-out register 0: at once
    #expect(try rig.cause() == (0x80, 0, 0x20))
    // Either reset ends a selection under way.
    for command: UInt8 in [0x02, 0x03] {
        try rig.write(8, 0x47)
        try rig.write(5, 1)
        try rig.select([0, 0, 0, 0, 0, 0], id: 4)
        try rig.write(3, command)
        #expect(rig.chip.selectionRemaining == 0)
        #expect(try rig.read(4) == 0)
    }
}

/// A read as the kernel does it: select, DMA transfer, status and message, message accepted.
@Test func espReadCommandThroughTheDMAChannel() throws {
    var rig = try Rig()
    try rig.select([0x08, 0, 0, 1, 2, 0])               // READ(6): two blocks from block 1
    #expect(rig.interrupts == ESP.interrupt)
    #expect(try rig.read(7) == 0x80)                    // the step, and an empty FIFO
    #expect(try rig.cause() == (0x81, 4, 0x18))         // function complete, bus service; data in
    #expect(try rig.read(6) == 0 && rig.interrupts == 0)
    try rig.write(3, 0x01)
    try rig.count(1024)
    try rig.write(3, 0x00)
    try rig.write(3, 0x90)
    #expect(try rig.read(3) == 0x90)
    #expect(!rig.chip.dmaIdle && !rig.chip.dmaSending)
    // Until the board lets DMA through nothing moves.
    #expect(rig.receive().isEmpty && !rig.chip.dmaEnabled)
    try rig.write(0x20, 0x38)
    #expect(rig.chip.dmaEnabled)
    let first = rig.receive(atMost: 1000)
    #expect(first.count == 1000 && rig.interrupts == 0)
    #expect(try rig.read(0) == 24 && rig.read(1) == 0)  // the counter, counting down
    let rest = rig.receive()
    #expect(first + rest == (512..<1536).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) })
    #expect(rig.chip.dmaIdle)
    try rig.write(0x20, 0x20)
    #expect(try rig.cause() == (0x93, 0, 0x10))         // bus service, terminal count, status phase
    #expect(try rig.read(3) == 0)                       // the phase changed
    #expect(try rig.read(1) == 0 && rig.read(0) == 0)
    #expect(try rig.finish() == 0)
    #expect(try rig.read(4) == 0x10)                    // terminal count stays until a count is loaded
    try rig.write(3, 0x80)
    #expect(try rig.read(4) == 0)
}

/// The count is larger than what the target has: the transfer ends by the change of phase,
/// and the counter says what was not moved. (The ROM asks INQUIRY for 66 bytes and reads 30.)
@Test func espTransferEndsWhenTheTargetChangesPhase() throws {
    var rig = try Rig()
    try rig.select([0x12, 0, 0, 0, 0x42, 0])
    #expect(try rig.cause() == (0x81, 4, 0x18))
    try rig.count(0x42)
    try rig.write(3, 0x90)
    try rig.write(0x20, 0x38)
    #expect(rig.receive().count == 36)
    #expect(try rig.cause() == (0x83, 0, 0x10))         // no terminal count
    #expect(try rig.read(1) == 0 && rig.read(0) == 0x1E)
    #expect(try rig.finish() == 0)
}

/// The count is smaller: terminal count with the target still in data in, and transfer pad
/// takes the rest and drops it.
@Test func espTransferPadDropsWhatIsLeft() throws {
    var rig = try Rig()
    try rig.select([0x08, 0, 0, 0, 1, 0])
    _ = try rig.cause()
    try rig.count(200)
    try rig.write(3, 0x90)
    try rig.write(0x20, 0x38)
    #expect(rig.receive().count == 200)
    #expect(try rig.cause() == (0x91, 0, 0x10))         // terminal count, and more data to come
    #expect(try rig.read(3) == 0x90)                    // same phase: the command stays
    try rig.count(256)
    try rig.write(3, 0x00)
    try rig.write(3, 0x98)
    #expect(try rig.cause() == (0x91, 0, 0x10))
    try rig.write(3, 0x98)
    #expect(try rig.cause() == (0x83, 0, 0x10))         // 56 were left of the 512
    #expect(try rig.read(0) == 200)
    #expect(try rig.finish() == 0)
}

/// Without DMA, transfer information takes one byte into the FIFO and interrupts for each.
@Test func espTransferWithoutDMAIsAByteAnInterrupt() throws {
    var rig = try Rig()
    try rig.count(0x1234)
    try rig.write(3, 0x80)
    try rig.select([0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0])   // READ CAPACITY: 8 bytes
    _ = try rig.cause()
    var capacity: [UInt8] = []
    for index in 0..<8 {
        try rig.write(3, 0x10)
        #expect(try rig.read(7) == 1)
        #expect(try rig.cause() == (index == 7 ? 0x83 : 0x81, 0, 0x10))
        capacity.append(try rig.read(2))
    }
    #expect(capacity == [0, 0, 0, 3, 0, 0, 2, 0])
    #expect(try rig.read(0) == 0x34 && rig.read(1) == 0x12)   // the counter is not used
    #expect(try rig.finish() == 0)
}

private func withWritableDisk(blocks: Int, _ body: (URL) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-esp-\(UUID().uuidString).img")
    #expect(FileManager.default.createFile(atPath: url.path, contents: Data(count: blocks * 512)))
    defer { try? FileManager.default.removeItem(at: url) }
    try body(url)
}

/// A write as the kernel does it; pad sends null bytes; a disk that cannot be written ends
/// the data early with CHECK CONDITION.
@Test func espWriteCommandThroughTheDMAChannel() throws {
    try withWritableDisk(blocks: 8) { url in
        var rig = Rig(chip: ESP(targets: [0: try SCSITarget(writableDisk: url)]))
        try rig.write(0x20, 0x20)
        try rig.write(8, 7)
        try rig.select([0x0A, 0, 0, 2, 2, 0])           // WRITE(6): two blocks at block 2
        #expect(try rig.cause() == (0x80, 4, 0x18))     // data out
        try rig.count(512)
        try rig.write(3, 0x90)
        #expect(rig.chip.dmaSending && !rig.chip.dmaIdle)
        try rig.write(0x20, 0x30)
        var accepted = 0
        for index in 0..<512 where rig.chip.dmaOut(UInt8(truncatingIfNeeded: index &* 3)) { accepted += 1 }
        let overrun = rig.chip.dmaOut(0xEE)             // the count has run out
        #expect(accepted == 512 && !overrun)
        rig.chip.dmaPassed(interrupts: &rig.interrupts)
        #expect(try rig.cause() == (0x90, 0, 0x10))     // terminal count; the target wants more
        #expect(try rig.read(7) == 0)
        try rig.write(3, 0x98)                          // the second block as null bytes
        #expect(try rig.cause() == (0x93, 0, 0x10))
        #expect(try rig.finish() == 0)
        let stored = try #require(rig.chip[target: 0]?.execute([0x08, 0, 0, 2, 2, 0]).data)
        #expect([UInt8](stored) == (0..<512).map { UInt8(truncatingIfNeeded: $0 &* 3) } + [UInt8](repeating: 0, count: 512))
    }
    var rig = try Rig()                                 // an image that cannot be written
    try rig.select([0x0A, 0, 0, 0, 2, 0])
    let selected = try rig.cause()
    if selected.status & 7 == 0 {
        try rig.count(1024)
        try rig.write(3, 0x90)
        try rig.write(0x20, 0x30)
        var taken = 0
        while rig.chip.dmaOut(0x11) { taken += 1 }
        rig.chip.dmaPassed(interrupts: &rig.interrupts)
        #expect(taken == 512)                           // refused at the end of the first block
        #expect(try rig.cause() == (0x83, 0, 0x10))
    }
    #expect(try rig.finish() == 2)
}

@Test func espBusResetInterruptsUnlessToldNotTo() throws {
    var rig = try Rig()
    _ = rig.chip[target: 0]?.execute([0xFF, 0, 0, 0, 0, 0])            // leaves sense in the target
    #expect(rig.chip[target: 0]?.execute([3, 0, 0, 0, 18, 0]).data[2] == 5)
    _ = rig.chip[target: 0]?.execute([0xFF, 0, 0, 0, 0, 0])
    try rig.select([0x08, 0, 0, 0, 1, 0])
    _ = try rig.cause()
    try rig.write(3, 0x03)
    #expect(try rig.cause() == (0x80, 0, 0x80))         // off the bus, SCSI reset
    #expect(rig.chip[target: 0]?.execute([3, 0, 0, 0, 18, 0]).data[2] == 0)   // the targets were reset
    // With reporting off (configuration 1, bit 6) nothing is left to read: the kernel resets
    // the bus this way and selects without reading the interrupt register.
    try rig.write(8, 0x57)
    try rig.write(3, 0x03)
    #expect(try rig.read(4) == 0 && rig.read(5) == 0)
    try rig.write(8, 0x17)
    try rig.select([0, 0, 0, 0, 0, 0])
    #expect(try rig.cause() == (0x83, 4, 0x18))
    #expect(try rig.finish() == 2)                       // reset unit attention
    try rig.select([3, 0, 0, 0, 18, 0])
    _ = try rig.cause()
    try rig.count(18)
    try rig.write(0x20, 0x38)
    try rig.write(3, 0x90)
    let sense = rig.receive()
    #expect(sense.count == 18 && sense[2] == 6 && sense[12] == 0x29)
    #expect(try rig.read(5) == 0x10)
    #expect(try rig.finish() == 0)
    try rig.select([0, 0, 0, 0, 0, 0])
    #expect(try rig.read(5) == 0x18)
    #expect(try rig.finish() == 0)
}

@Test func espCommandsOfTheWrongStateAreIllegalAndTheRestStop() throws {
    var rig = try Rig()
    // Off the bus: the initiator's and the target's commands, and what is no command.
    for command: UInt8 in [0x10, 0x90, 0x11, 0x12, 0x18, 0x1A, 0x20, 0x2B, 0x05, 0x47, 0x7F] {
        try rig.write(3, command)
        #expect(try rig.cause() == (0x80, 0, 0x40))
        #expect(try rig.read(3) == 0)
    }
    for command: UInt8 in [0x00, 0x01, 0x07, 0x44, 0xC4] {              // these do not interrupt
        try rig.write(3, command)
        #expect(try rig.read(4) & 0x80 == 0)
        #expect(try rig.read(3) == command)
    }
    // Commands of the manual's that no guest gives.
    for command: UInt8 in [0x40, 0x43, 0x45, 0x46, 0xC2, 0x04] {
        #expect(throws: ESP.Unsupported.self) { try rig.write(3, command) }
    }
    try rig.select([0x08, 0, 0, 0, 1, 0])
    _ = try rig.cause()
    // On the bus: the disconnected state's commands are illegal, and the command goes on.
    for command: UInt8 in [0x41, 0x42, 0x44] {
        try rig.write(3, command)
        #expect(try rig.cause() == (0x81, 0, 0x40))
    }
    for command: UInt8 in [0x11, 0x12, 0x18, 0x1A, 0x1B, 0x91] {        // not in this phase, or not modelled
        #expect(throws: ESP.Unsupported.self) { try rig.write(3, command) }
    }
    try rig.count(512)
    try rig.write(3, 0x90)
    #expect(throws: ESP.Unsupported.self) { try rig.write(3, 0x01) }    // behind one still executing
    try rig.write(3, 0x02)                                              // a reset is not behind anything
    #expect(rig.chip.dmaIdle)
    #expect(try rig.read(4) == 0 && rig.read(8) == 0)
    // A first byte that is not an IDENTIFY message.
    try rig.write(8, 7)
    #expect(throws: ESP.Unsupported.self) { try rig.select([0, 0, 0, 0, 0, 0], identify: 0x08) }
}

/// The IDENTIFY message names the logical unit, and there is only unit 0.
@Test func espIdentifyNamesTheUnit() throws {
    var rig = try Rig()
    try rig.select([0x12, 0, 0, 0, 36, 0], identify: 0xC1)
    #expect(try rig.cause() == (0x81, 4, 0x18))
    try rig.count(36)
    try rig.write(3, 0x90)
    try rig.write(0x20, 0x38)
    #expect(rig.receive().first == 0x7F)                // no such unit
    _ = try rig.cause()
    #expect(try rig.finish() == 0)
    // Select without ATN sends the command alone.
    try rig.write(3, 0x01)
    try rig.write(4, 0)
    for byte: UInt8 in [0, 0, 0, 0, 0, 0] { try rig.write(2, byte) }
    try rig.write(3, 0x41)
    #expect(try rig.cause() == (0x93, 4, 0x18))         // terminal count is still up from the read
    #expect(try rig.finish() == 0)
}

/// NeXT's two registers beside the chip.
@Test func espBoardRegistersGateResetAndFlush() throws {
    var rig = Rig(chip: ESP(targets: [0: try SCSITarget(image: Data(count: 512), medium: .disk)]))
    try rig.write(8, 7)
    try rig.write(0x20, 0x80)
    #expect(try rig.read(0x20) == 0x80)
    try rig.write(0x21, 0x5A)                           // stored, and nothing else
    #expect(try rig.read(0x21) == 0x5A)
    try rig.select([0, 0, 0, 0, 0, 0])
    #expect(try rig.read(4) & 0x80 != 0 && rig.interrupts == 0)       // bit 5 clear: not passed on
    try rig.write(0x20, 0xA0)
    #expect(rig.interrupts == ESP.interrupt)
    try rig.write(0x20, 0x80)
    #expect(rig.interrupts == 0)
    var asked = rig.chip.takeFlushRequest()
    #expect(!asked)
    try rig.write(0x20, 0xBC)                           // bit 2 asks for the channel to be flushed
    #expect(!rig.chip.dmaIdle)
    asked = rig.chip.takeFlushRequest()
    let again = rig.chip.takeFlushRequest()
    #expect(asked && !again)
    #expect(rig.chip.dmaIdle)
    try rig.write(8, 0x17)
    try rig.count(0x0102)
    try rig.write(3, 0x80)
    try rig.write(0x20, 0xA2)                           // bit 1 resets the chip
    #expect(try rig.read(4) == 0 && rig.read(8) == 0 && rig.interrupts == 0)
    #expect(try rig.read(0) == 2 && rig.read(1) == 1)   // a reset leaves the counter
    #expect(try rig.read(0x20) == 0xA2 && rig.read(0x21) == 0x5A)
    try rig.write(0x20, 0xA0)
    try rig.write(8, 0x57)
    try rig.select([0, 0, 0, 0, 0, 0])                  // and no NOP is needed after it
    #expect(try rig.cause() == (0x83, 4, 0x18))
    rig.chip.reset(interrupts: &rig.interrupts)         // the board's reset: all of it as new
    #expect(try rig.read(0x20) == 0 && rig.read(0x21) == 0 && rig.read(0) == 0 && rig.read(4) == 0)
    #expect(rig.chip[target: 0]?.hasMedia == true)
}
// Reset/abort scenarios adapted from MacXT2's SCSIBusResetTests and
// SCSIControllerTransferTests, retaining MacXT's completed whole-block writes.
@Test(arguments: [false, true], [0, 1, 2, 3])
func espPartialTransferResetRejectsStaleDMA(writing: Bool, reset: Int) throws {
    for prefix in [17, 529] {
        try withWritableDisk(blocks: 8) { url in
            let original = (0..<4096).map { UInt8(truncatingIfNeeded: $0 * 7 + $0 / 512) }
            try Data(original).write(to: url)
            var expected = original
            var rig = Rig(chip: ESP(targets: [0: try SCSITarget(writableDisk: url)]))
            try rig.write(8, 7)
            try rig.write(0x20, 0x30)
            try rig.select([writing ? 0x0A : 0x08, 0, 0, 1, 2, 0])
            #expect(try rig.cause() == (writing ? 0x80 : 0x81, 4, 0x18))
            try rig.count(1024)
            try rig.write(3, 0x90)
            let partial = [UInt8](repeating: 0xA5, count: prefix)
            if writing {
                var accepted = 0
                for byte in partial where rig.chip.dmaOut(byte) { accepted += 1 }
                #expect(accepted == prefix)
                rig.chip.dmaPassed(interrupts: &rig.interrupts)
                let whole = prefix / 512 * 512
                expected.replaceSubrange(512..<(512 + whole), with: partial.prefix(whole))
            } else {
                #expect(rig.receive(atMost: prefix) == Array(original[512..<(512 + prefix)]))
            }
            #expect(!rig.chip.dmaIdle && rig.interrupts == 0)
            #expect(try rig.read(0) == UInt8(truncatingIfNeeded: 1024 - prefix))
            #expect(try rig.read(1) == UInt8((1024 - prefix) >> 8))
            switch reset {
            case 0: try rig.write(3, 3)             // SCSI bus reset
            case 1: try rig.write(3, 2)             // chip command
            case 2:
                try rig.write(0x20, 0x32)          // board glue reset
                try rig.write(0x20, 0x30)
            default: rig.chip.reset(interrupts: &rig.interrupts)
            }
            #expect(rig.chip.dmaIdle && !rig.chip.dmaSending)
            #expect(try rig.read(5) == (reset == 0 ? 0x80 : 0))
            let low = try rig.read(0), high = try rig.read(1)
            for _ in 0..<3 {
                let staleIn = rig.chip.dmaIn(), staleOut = rig.chip.dmaOut(0xEE)
                rig.chip.dmaPassed(interrupts: &rig.interrupts)
                #expect(staleIn == nil && !staleOut)
                #expect(try rig.read(5) == 0)
            }
            #expect(try rig.read(0) == low && rig.read(1) == high)
            #expect(rig.interrupts == 0)
            #expect(try Data(contentsOf: url) == Data(expected))
            // Even a new transfer command cannot revive the disconnected transfer.
            try rig.count(1024 - prefix)
            try rig.write(3, 0x90)
            #expect(try rig.read(5) == 0x40)
            let staleIn = rig.chip.dmaIn(), staleOut = rig.chip.dmaOut(0xEE)
            rig.chip.dmaPassed(interrupts: &rig.interrupts)
            #expect(staleIn == nil && !staleOut && rig.chip.dmaIdle)
            #expect(try rig.read(5) == 0)
            #expect(try Data(contentsOf: url) == Data(expected))

            try rig.write(8, 7)
            try rig.write(0x20, 0x30)
            // Clear reset unit attention through the controller, not by bypassing it.
            try rig.select([3, 0, 0, 0, 18, 0])
            #expect(try rig.read(5) == 0x18)
            try rig.count(18)
            try rig.write(3, 0x90)
            #expect(rig.receive().count == 18)
            #expect(try rig.read(5) == 0x10)
            #expect(try rig.finish() == 0)
            try rig.select([writing ? 0x0A : 0x08, 0, 0, 4, 1, 0])
            #expect(try rig.read(5) == 0x18)
            try rig.count(512)
            try rig.write(3, 0x90)
            if writing {
                let fresh = (0..<512).map { UInt8(truncatingIfNeeded: $0 * 11 + 3) }
                var accepted = 0
                for byte in fresh where rig.chip.dmaOut(byte) { accepted += 1 }
                #expect(accepted == fresh.count)
                rig.chip.dmaPassed(interrupts: &rig.interrupts)
                expected.replaceSubrange(2048..<2560, with: fresh)
            } else {
                #expect(rig.receive() == Array(original[2048..<2560]))
            }
            #expect(try rig.cause() == (0x93, 0, 0x10))
            #expect(rig.chip.dmaIdle)
            #expect(try rig.finish() == 0)
            #expect(try Data(contentsOf: url) == Data(expected))
        }
    }
}



@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ESP_FIFO_BENCHMARK"] == "1"))
func espFIFOBenchmark() throws {
    let rounds = 65_536
    for depth in [1, 16] {
        var samples: [Double] = []
        for sample in 0..<8 {
            var chip = ESP()
            var interrupts: UInt32 = 0
            var sum: UInt64 = 0
            let start = ProcessInfo.processInfo.systemUptime
            for round in 0..<rounds {
                for index in 0..<depth {
                    try chip.writeByte(UInt8(truncatingIfNeeded: round + index), at: 0x02014002, interrupts: &interrupts)
                }
                for _ in 0..<depth { sum += UInt64(try chip.readByte(at: 0x02014002, interrupts: &interrupts)) }
            }
            let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
            #expect(sum == UInt64(rounds * depth * 255 / 2))
            if sample > 0 { samples.append(ms) }
        }
        print("ESP_FIFO depth=\(depth) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
    }
}
