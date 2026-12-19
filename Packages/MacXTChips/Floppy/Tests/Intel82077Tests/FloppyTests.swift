import Foundation
import Testing
import EmulatorMedia
import Intel82077

/// The board's DMA channel as a stretch of memory: `next` runs to `limit`.
private struct Channel: FloppyDMA {
    var next = 0
    var limit = 0
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws {
        while next < limit, let byte = nextByte() {
            ram[next] = byte
            next += 1
        }
    }
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws {
        while next < limit, accept(ram[next]) { next += 1 }
    }
}

/// The controller as the guests drive it: out of reset, configured as NeXT's ROM and kernels do.
private struct Rig {
    var chip: Floppy
    var dma = Channel()
    var ram = [UInt8](repeating: 0xEE, count: 40_000)
    var interrupts: UInt32 = 0
    var now: UInt64 = 1_000

    init(_ chip: Floppy = Floppy(), rate: UInt8 = 0, configure: Bool = true) throws {
        self.chip = chip
        try write(2, 0x04)
        if configure {
            try send([0x13, 0x00, 0x58, 0x00])      // implied seek on, polling off
            try write(4, rate)
            try write(7, rate)
            try send([0x03, 0xD2, 0x10])            // step rate $D, DMA
            try write(8, 0x40)                      // the DMA channel is the floppy's
        }
    }
    mutating func read(_ register: UInt32) -> UInt8 { chip.read(register, interrupts: &interrupts) }
    mutating func write(_ register: UInt32, _ value: UInt8) throws {
        try chip.write(value, to: register, now: now, interrupts: &interrupts)
    }
    mutating func send(_ bytes: [UInt8]) throws { for byte in bytes { try write(5, byte) } }
    mutating func results(_ count: Int) -> [UInt8] { (0..<count).map { _ in read(5) } }
    /// Runs device time to the controller's next deadline; nil when it has none.
    mutating func step() throws -> UInt64? {
        guard let due = chip.deadline else { return nil }
        let waited = due - now
        now = due
        try chip.event(now: now, dma: &dma, ram: &ram, interrupts: &interrupts)
        return waited
    }
    /// Runs to the interrupt and answers how long that took.
    mutating func untilInterrupt() throws -> UInt64 {
        var total: UInt64 = 0
        while interrupts & Floppy.interrupt == 0, let waited = try step() { total += waited }
        return total
    }
}

private func disk(_ bytes: Int = 1_474_560) -> Media {
    Media(data: Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 / 512 &* 7 &+ $0) }))
}
private func sector(_ number: Int) -> [UInt8] {
    (number * 512..<number * 512 + 512).map { UInt8(truncatingIfNeeded: $0 / 512 &* 7 &+ $0) }
}
private func withWritableDisk(_ bytes: Int = 1_474_560, _ body: (URL) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-floppy-\(UUID().uuidString).img")
    #expect(FileManager.default.createFile(atPath: url.path, contents: Data(repeating: 0x11, count: bytes)))
    defer { try? FileManager.default.removeItem(at: url) }
    try body(url)
}

@Test func floppyRegistersAtRest() throws {
    var chip = Floppy(), interrupts: UInt32 = 0
    #expect(chip.hasDrive && !chip.hasMedia && chip.deadline == nil)
    #expect(chip.read(0, interrupts: &interrupts) == 0x06)     // index and write protect lines idle, at track 0
    #expect(chip.read(1, interrupts: &interrupts) == 0xC0)
    #expect(chip.read(2, interrupts: &interrupts) == 0x00)
    #expect(chip.read(4, interrupts: &interrupts) == 0x00)     // held in reset: no request for a byte
    #expect(chip.read(5, interrupts: &interrupts) == 0x00)
    #expect(chip.read(7, interrupts: &interrupts) == 0x78)
    #expect(chip.read(8, interrupts: &interrupts) == 0x00)
    // The FIFO takes nothing while the reset bit of DOR is 0.
    try chip.write(0x08, to: 5, now: 0, interrupts: &interrupts)
    #expect(chip.read(4, interrupts: &interrupts) == 0 && chip.read(5, interrupts: &interrupts) == 0)
    // DOR gives back what was written; status register B shows its motor and select bits.
    for value: UInt8 in [0x04, 0x05, 0x06, 0x07, 0x14, 0x2D] {
        try chip.write(value, to: 2, now: 0, interrupts: &interrupts)
        #expect(chip.read(2, interrupts: &interrupts) == value)
        #expect(chip.read(1, interrupts: &interrupts) == 0xC0 | (value & 1) << 5 | (value >> 4) & 3)
    }
    // DSR and CCR both set the data rate, which the input register shows.
    for (rate, shown): (UInt8, UInt8) in [(0, 0x78), (1, 0x7B), (2, 0x7D), (3, 0x7E)] {
        try chip.write(0x1C | rate, to: 4, now: 0, interrupts: &interrupts)
        #expect(chip.read(7, interrupts: &interrupts) == shown)
        try chip.write(0, to: 7, now: 0, interrupts: &interrupts)
        try chip.write(rate, to: 7, now: 0, interrupts: &interrupts)
        #expect(chip.read(7, interrupts: &interrupts) == shown)
    }
    #expect(interrupts == 0)
}

@Test func floppyDriveAndDiskAsTheBoardShowsThem() throws {
    var interrupts: UInt32 = 0
    var none = Floppy(drive: false)
    #expect(!none.hasDrive)
    #expect(none.read(8, interrupts: &interrupts) == 0x04)     // bit 2: no drive
    #expect(none.read(0, interrupts: &interrupts) == 0x16)     // no line is driven
    var chip = Floppy()
    #expect(throws: Floppy.ImageError.self) { try chip.insert(Media(data: Data(count: 1_000_000))) }
    for (bytes, code): (Int, UInt8) in [(737_280, 3), (1_474_560, 2), (2_949_120, 1)] {   // NeXT's FD_MID codes
        try chip.insert(Media(data: Data(count: bytes)))
        #expect(chip.hasMedia && chip.read(8, interrupts: &interrupts) == code)
    }
    #expect(chip.read(0, interrupts: &interrupts) == 0x04)     // an image that cannot be written: write protect low
    try chip.write(0x42, to: 8, now: 0, interrupts: &interrupts)      // the kernel's read-modify-write
    #expect(chip.hasMedia && chip.read(8, interrupts: &interrupts) == 1)
    chip.reset(interrupts: &interrupts)
    #expect(chip.hasMedia)
    try chip.write(0xC0, to: 8, now: 0, interrupts: &interrupts)      // bit 7 ejects
    #expect(!chip.hasMedia && chip.read(8, interrupts: &interrupts) == 0)
    #expect(chip.read(0, interrupts: &interrupts) == 0x06)
}

/// What NeXTSTEP's driver does to find the controller, with the values it was seen to write.
@Test func floppyKernelProbe() throws {
    var rig = try Rig(configure: false)
    try rig.write(2, 0x00)
    try rig.write(2, 0x04)
    try rig.write(4, 0x00)
    try rig.write(7, 0x00)
    #expect(rig.read(4) == 0x80)
    #expect(rig.chip.deadline == rig.now + Floppy.pollDelay)
    try rig.write(5, 0x13)
    #expect(rig.read(4) == 0x90)                    // a command is being given
    try rig.send([0x00, 0x58, 0x00])
    #expect(rig.read(4) == 0x80)
    #expect(rig.chip.deadline == nil)               // CONFIGURE turned polling off in time
    try rig.write(4, 0x1F)
    try rig.write(7, 0x03)
    try rig.send([0x03, 0xA4, 0x1E])
    try rig.send([0x12, 0x03])
    try rig.write(2, 0x14)
    #expect(rig.read(2) == 0x14 && rig.read(0) == 0x06 && rig.read(4) == 0x80)
    #expect(rig.interrupts == 0 && rig.chip.deadline == nil)
}

@Test func floppyPollingInterruptAfterAReset() throws {
    var rig = try Rig(configure: false)
    #expect(try rig.step() == Floppy.pollDelay)
    #expect(rig.interrupts == Floppy.interrupt && rig.read(0) & 0x80 != 0)
    // One interrupt, four drives to answer for.
    for drive: UInt8 in 0..<4 {
        try rig.send([0x08])
        #expect(rig.interrupts == 0)
        #expect(rig.read(4) == 0xD0)
        #expect(rig.results(2) == [0xC0 | drive, 0])
    }
    try rig.send([0x08])
    #expect(rig.results(1) == [0x80] && rig.read(4) == 0x80)   // nothing to report
    // The reset of DSR is over at once and polls again; the reset of DOR waits to be let go.
    try rig.write(4, 0x80)
    #expect(rig.chip.deadline == rig.now + Floppy.pollDelay)
    try rig.write(2, 0x00)
    #expect(rig.chip.deadline == nil && rig.read(4) == 0)
    try rig.write(2, 0x0C)
    #expect(rig.chip.deadline == rig.now + Floppy.pollDelay)
}

@Test func floppySeekTakesTheStepRateOfSpecify() throws {
    var rig = try Rig()
    try rig.insertDisk()
    try rig.send([0x0F, 0x00, 0x01])
    #expect(rig.read(4) == 0x81)                    // drive 0 is seeking
    #expect(try rig.untilInterrupt() == 3_000)      // (16 - $D) ms a step at 500 kbit/s
    #expect(rig.read(0) == 0x94)                    // interrupt; off track 0; the test disk is protected
    try rig.send([0x08])
    #expect(rig.interrupts == 0 && rig.results(2) == [0x20, 0x01])
    #expect(rig.read(4) == 0x80)
    try rig.write(7, 2)                             // 250 kbit/s: twice as long
    try rig.send([0x0F, 0x04, 0x4F])
    #expect(try rig.untilInterrupt() == 78 * 6_000)
    try rig.send([0x08])
    #expect(rig.results(2) == [0x20, 0x4F])
    try rig.send([0x07, 0x00])
    #expect(try rig.untilInterrupt() == 79 * 6_000)
    try rig.send([0x08])
    #expect(rig.results(2) == [0x20, 0x00] && rig.read(0) & 0x10 == 0)
    // With no drive no track 0 answers a recalibrate: equipment check after 79 steps.
    var bare = try Rig(Floppy(drive: false))
    try bare.send([0x07, 0x00])
    #expect(try bare.untilInterrupt() == 79 * 3_000)
    try bare.send([0x08])
    #expect(bare.results(2) == [0x70, 0x00])
}

private extension Rig {
    mutating func insertDisk(_ bytes: Int = 1_474_560) throws { try chip.insert(disk(bytes)) }
    mutating func aim(at start: Int, bytes: Int) {
        dma.next = start
        dma.limit = start + bytes
    }
}

/// The kernel's first commands on a disk, as traced: READ ID, then one sector, then a run.
@Test func floppyReadsAsTheKernelDoes() throws {
    var rig = try Rig()
    try rig.insertDisk()
    try rig.send([0x4A, 0x00])
    #expect(rig.read(4) == 0x10)                    // executing: no byte wanted or offered
    #expect(try rig.untilInterrupt() == 200_000 / 18)
    #expect(rig.read(4) == 0xD0)
    #expect(rig.results(6) == [0x00, 0x00, 0x00, 0x00, 0x00, 0x01])
    #expect(rig.read(0) & 0x80 != 0 && rig.interrupts != 0)    // until the last byte is read
    #expect(rig.results(1) == [0x02])
    #expect(rig.read(0) & 0x80 == 0 && rig.interrupts == 0 && rig.read(4) == 0x80)

    rig.aim(at: 0, bytes: 512)
    try rig.send([0x46, 0x00, 0x00, 0x00, 0x01, 0x02, 0x01, 0x1B, 0xFF])
    #expect(try rig.untilInterrupt() == 200_000 / 18)
    // No terminal count reaches the chip: the last sector asked for ends the command as an
    // end of cylinder. Seek end, because implied seeks are on.
    #expect(rig.results(7) == [0x60, 0x80, 0x00, 0x00, 0x00, 0x02, 0x02])
    #expect(Array(rig.ram[0..<512]) == sector(0) && rig.ram[512] == 0xEE)

    // Head 1 of cylinder 5, sectors 11 to 18, with the seek implied.
    rig.aim(at: 1024, bytes: 8 * 512)
    try rig.send([0x46, 0x04, 0x05, 0x01, 0x0B, 0x02, 0x12, 0x1B, 0xFF])
    #expect(try rig.untilInterrupt() == 5 * 3_000 + 8 * (200_000 / 18))
    #expect(rig.results(7) == [0x64, 0x80, 0x00, 0x05, 0x01, 0x13, 0x02])
    let first = (5 * 2 + 1) * 18 + 10
    #expect(Array(rig.ram[1024..<1536]) == sector(first) && Array(rig.ram[4608..<5120]) == sector(first + 7))
}

@Test func floppyReadsThatFail() throws {
    // The ROM tries a 1.44 MB disk at 1 Mbit/s first: no address mark in two turns of the disk.
    var rig = try Rig(rate: 3)
    try rig.insertDisk()
    rig.aim(at: 0, bytes: 512)
    try rig.send([0x46, 0x00, 0x00, 0x00, 0x01, 0x02, 0x01, 0x20, 0xFF])
    #expect(try rig.untilInterrupt() == 400_000)
    #expect(rig.results(7) == [0x60, 0x01, 0x00, 0x00, 0x00, 0x01, 0x02])
    try rig.send([0x4A, 0x00])
    #expect(try rig.untilInterrupt() == 400_000)
    #expect(rig.results(7) == [0x40, 0x01, 0x00, 0x00, 0x00, 0x01, 0x02])
    #expect(rig.dma.next == 0)

    try rig.write(7, 0)
    // No sector 19 on a track of 18: the read runs off the track.
    rig.aim(at: 0, bytes: 2048)
    try rig.send([0x46, 0x00, 0x00, 0x00, 0x12, 0x02, 0x14, 0x1B, 0xFF])
    _ = try rig.untilInterrupt()
    #expect(rig.results(7) == [0x60, 0x04, 0x00, 0x00, 0x00, 0x13, 0x02])
    #expect(rig.dma.next == 512)
    // A head, a size or (without implied seeks) a cylinder that no sector under the head has.
    for command: [UInt8] in [[0x46, 0x00, 0x00, 0x01, 0x01, 0x02, 0x01, 0x1B, 0xFF], [0x46, 0x00, 0x00, 0x00, 0x01, 0x03, 0x01, 0x1B, 0xFF]] {
        try rig.send(command)
        #expect(try rig.untilInterrupt() == 400_000)
        #expect(rig.results(3) == [0x60, 0x04, 0x00])
        _ = rig.results(4)
    }
    try rig.send([0x13, 0x00, 0x18, 0x00])          // implied seeks off
    try rig.send([0x46, 0x00, 0x07, 0x00, 0x01, 0x02, 0x01, 0x1B, 0xFF])
    #expect(try rig.untilInterrupt() == 400_000)
    #expect(rig.results(7) == [0x40, 0x04, 0x10, 0x00, 0x00, 0x01, 0x02])   // no data, wrong cylinder
    // The channel takes less than the sector: overrun.
    rig.aim(at: 0, bytes: 256)
    try rig.send([0x46, 0x00, 0x00, 0x00, 0x01, 0x02, 0x01, 0x1B, 0xFF])
    _ = try rig.untilInterrupt()
    #expect(rig.results(7) == [0x40, 0x10, 0x00, 0x00, 0x00, 0x01, 0x02])
    // And with the channel not the floppy's (bit 6 of the board's register), nothing at all.
    try rig.write(8, 0x00)
    rig.aim(at: 0, bytes: 512)
    try rig.send([0x46, 0x00, 0x00, 0x00, 0x01, 0x02, 0x01, 0x1B, 0xFF])
    _ = try rig.untilInterrupt()
    #expect(rig.results(7)[1] == 0x10 && rig.dma.next == 0)
    // No disk: nothing to find.
    rig.chip.eject()
    try rig.send([0x4A, 0x00])
    #expect(try rig.untilInterrupt() == 400_000)
    #expect(rig.results(7)[1] == 0x01)
}

@Test func floppyWritesSectors() throws {
    try withWritableDisk { url in
        var rig = try Rig()
        try rig.chip.insert(Media(url: url, writable: true))
        #expect(rig.read(0) == 0x06)
        for index in 0..<1024 { rig.ram[2000 + index] = UInt8(truncatingIfNeeded: index &* 5) }
        rig.aim(at: 2000, bytes: 1024)
        try rig.send([0x45, 0x04, 0x02, 0x01, 0x11, 0x02, 0x12, 0x1B, 0xFF])
        #expect(try rig.untilInterrupt() == 2 * 3_000 + 2 * (200_000 / 18))
        #expect(rig.results(7) == [0x64, 0x80, 0x00, 0x02, 0x01, 0x13, 0x02])
        // The channel runs dry in the second sector: the first is written, then an overrun.
        rig.aim(at: 2000, bytes: 768)
        try rig.send([0x45, 0x00, 0x00, 0x00, 0x01, 0x02, 0x02, 0x1B, 0xFF])
        _ = try rig.untilInterrupt()
        #expect(rig.results(7) == [0x60, 0x10, 0x00, 0x00, 0x00, 0x02, 0x02])
        let file = try Data(contentsOf: url)
        let at = ((2 * 2 + 1) * 18 + 16) * 512
        #expect([UInt8](file[at..<at + 1024]) == Array(rig.ram[2000..<3024]))
        #expect([UInt8](file[0..<512]) == Array(rig.ram[2000..<2512]) && file[512] == 0x11)
    }
    // A disk that cannot be written: not writable, at once.
    var rig = try Rig()
    try rig.insertDisk()
    rig.aim(at: 0, bytes: 512)
    try rig.send([0x45, 0x00, 0x00, 0x00, 0x01, 0x02, 0x01, 0x1B, 0xFF])
    #expect(try rig.untilInterrupt() == 0)
    #expect(rig.results(7) == [0x60, 0x02, 0x00, 0x00, 0x00, 0x01, 0x02] && rig.dma.next == 0)
    try rig.send([0x4D, 0x00, 0x02, 0x12, 0x65, 0x5A])
    #expect(try rig.untilInterrupt() == 0)
    #expect(rig.results(7)[1] == 0x02)
}

/// A track formatted as NeXT's fdform does it: 18 addresses of four bytes through the DMA
/// channel, the fill byte $5A.
@Test func floppyFormatsATrack() throws {
    try withWritableDisk { url in
        var rig = try Rig()
        try rig.chip.insert(Media(url: url, writable: true))
        try rig.send([0x0F, 0x04, 0x03])
        _ = try rig.untilInterrupt()
        try rig.send([0x08])
        _ = rig.results(2)
        let order = [1, 10, 2, 11, 3, 12, 4, 13, 5, 14, 6, 15, 7, 16, 8, 17, 9, 18]   // interleaved
        for (index, number) in order.enumerated() {
            rig.ram.replaceSubrange(index * 4..<index * 4 + 4, with: [3, 1, UInt8(number), 2])
        }
        rig.aim(at: 0, bytes: 80)
        try rig.send([0x4D, 0x04, 0x02, 0x12, 0x65, 0x5A])
        #expect(rig.read(4) == 0x10)
        #expect(try rig.untilInterrupt() == 18 * (200_000 / 18))    // one turn of the disk
        let result = rig.results(7)
        #expect(Array(result[0..<5]) == [0x04, 0x00, 0x00, 0x03, 0x01])   // ended normally; the rest is undefined
        #expect(rig.dma.next == 72)
        var file = try Data(contentsOf: url)
        let track = (3 * 2 + 1) * 18 * 512
        #expect(file[track..<track + 18 * 512].allSatisfy { $0 == 0x5A })
        #expect(file[track - 1] == 0x11 && file[track + 18 * 512] == 0x11)
        // An address the track does not have leaves nothing; so does a data rate that is not the disk's.
        rig.ram.replaceSubrange(0..<8, with: [3, 1, 40, 2, 9, 1, 1, 2])
        rig.aim(at: 0, bytes: 16)
        try rig.send([0x4D, 0x04, 0x02, 0x02, 0x65, 0xA5])
        _ = try rig.untilInterrupt()
        #expect(rig.results(7)[0] == 0x04)
        try rig.write(7, 2)
        rig.ram.replaceSubrange(0..<4, with: [3, 1, 1, 2])
        rig.aim(at: 0, bytes: 16)
        try rig.send([0x4D, 0x04, 0x02, 0x01, 0x65, 0xA5])
        _ = try rig.untilInterrupt()
        #expect(rig.results(7)[0] == 0x04)
        file = try Data(contentsOf: url)
        #expect(!file.contains(0xA5))
        // The addresses run out: overrun.
        try rig.write(7, 0)
        rig.aim(at: 0, bytes: 4)
        try rig.send([0x4D, 0x04, 0x02, 0x12, 0x65, 0x5A])
        _ = try rig.untilInterrupt()
        #expect(rig.results(7)[1] == 0x10)
    }
}

@Test func floppyStopsAtWhatNoGuestGives() throws {
    let given: Set<UInt8> = [0x03, 0x07, 0x08, 0x0F, 0x12, 0x13, 0x4A, 0x45, 0x46, 0x4D]
    for byte in UInt8.min...UInt8.max where !given.contains(byte) {
        var rig = try Rig()
        #expect(throws: Floppy.Unsupported.command(byte)) { try rig.write(5, byte) }
    }
    var rig = try Rig()
    try rig.insertDisk()
    #expect(throws: Floppy.Unsupported.drive(1)) { try rig.send([0x0F, 0x01, 0x02]) }
    #expect(throws: Floppy.Unsupported.drive(2)) { try rig.send([0x4A, 0x06]) }
    #expect(throws: Floppy.Unsupported.nonDMA) { try rig.send([0x03, 0xD2, 0x11]) }
    // A byte for the FIFO while a command executes, a head moves or a result waits.
    try rig.send([0x4A, 0x00])
    #expect(throws: Floppy.Unsupported.busy(0x08)) { try rig.write(5, 0x08) }
    _ = try rig.untilInterrupt()
    #expect(throws: Floppy.Unsupported.busy(0x08)) { try rig.write(5, 0x08) }
    _ = rig.results(7)
    try rig.send([0x0F, 0x00, 0x09])
    #expect(throws: Floppy.Unsupported.busy(0x08)) { try rig.write(5, 0x08) }
    // A reset through DOR drops it all.
    try rig.write(2, 0x00)
    #expect(rig.chip.deadline == nil && rig.interrupts == 0)
    try rig.write(2, 0x04)
    try rig.send([0x13, 0x00, 0x58, 0x00])
    try rig.send([0x08])
    #expect(rig.results(1) == [0x80])
}
