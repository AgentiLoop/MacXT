import EmulatorMedia
import Intel82077
import Foundation
import Testing
@testable import MacXT

// Expected behaviour with a drive connected.
private func floppyROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

/// A disk image whose every sector starts with its number and is filled with a byte of it.
private func diskImage(bytes: Int = 1_474_560) -> Data {
    var image = Data(count: bytes)
    for sector in 0..<bytes / 512 {
        image.replaceSubrange(sector * 512..<sector * 512 + 512, with: [UInt8](repeating: UInt8(truncatingIfNeeded: sector &* 3 &+ 1), count: 512))
        image[sector * 512] = UInt8(sector >> 8)
        image[sector * 512 + 1] = UInt8(truncatingIfNeeded: sector)
    }
    return image
}

private func advance(_ bus: inout NeXTBus, microseconds: Int) throws {
    for _ in 0..<NeXTBus.instructions(forMicroseconds: microseconds) { try bus.tick() }
}

private func send(_ bus: inout NeXTBus, _ bytes: [UInt8]) throws {
    for byte in bytes { try bus.writeByte(byte, at: 0x0201_4105) }
}

private func results(_ bus: inout NeXTBus, _ count: Int) throws -> [UInt8] {
    try (0..<count).map { _ in try bus.readByte(at: 0x0201_4105) }
}

/// A machine with a disk in its drive, the controller out of reset with the DMA channel,
/// the motor on and the reset's polling interrupt acknowledged.
private func startedBus(_ media: Media?, rate: UInt8 = 0) throws -> NeXTBus {
    var bus = try NeXTBus(rom: floppyROM(), model: .m68040, floppyDrive: true)
    if let media { try bus.insertFloppy(media) }
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x40, at: 0x0201_4108)
    try bus.writeByte(0x14, at: 0x0201_4102)
    try send(&bus, [0x13, 0, 0x58, 0]) // CONFIGURE: implied seek, no polling
    try send(&bus, [0x03, 0xD1, 0x02]) // SPECIFY: step rate $D, a step every 3 ms at 500 kbit/s
    try bus.writeByte(rate, at: 0x0201_4107)
    return bus
}

private func setDMA(_ bus: inout NeXTBus, next: UInt32, limit: UInt32, toMemory: Bool) throws {
    try bus.writeLong(next, at: 0x0200_4010)
    try bus.writeLong(limit, at: 0x0200_4014)
    try bus.writeLong(toMemory ? 0x0005_0000 : 0x0001_0000, at: 0x0200_0010)
}

@Test func floppyDriveReportsItsDiskAndPollsAfterReset() throws {
    var bus = try NeXTBus(rom: floppyROM(), model: .m68040, floppyDrive: true)
    #expect(bus.floppyHasMedia == false)
    // Status: media ID 0 without a disk, then 3, 2 and 1 for 720 KiB, 1.44 and 2.88 MiB.
    #expect(try bus.readByte(at: 0x0201_4108) == 0)
    for (size, id) in zip(Floppy.sizes, [UInt8(3), 2, 1]) {
        try bus.insertFloppy(Media(data: Data(count: size)))
        #expect(try bus.readByte(at: 0x0211_4108) == id)
    }
    #expect(throws: Floppy.ImageError.self) { try bus.insertFloppy(Media(data: Data(count: 1_474_561))) }
    #expect(bus.floppyHasMedia == true)
    // Registers: A has "not write-protected" clear for a read-only image; B, the board's
    // two, the main status before the controller leaves reset.
    #expect(try bus.readLong(at: 0x0201_4100) == 0x00C0_0003)
    #expect(try bus.readByte(at: 0x0201_4104) == 0)
    #expect(try bus.readByte(at: 0x0201_4106) == 0x41)
    // Leaving reset: ready, and one interrupt a second later.
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeByte(0x14, at: 0x0201_4102)
    #expect(try bus.readByte(at: 0x0201_4104) == 0x80)
    #expect(try bus.readByte(at: 0x0201_4102) == 0x14)
    try advance(&bus, microseconds: 999_990)
    #expect(bus.interruptLevel == 0)
    try advance(&bus, microseconds: 20)
    #expect(bus.interruptLevel == 3)
    #expect(try bus.readByte(at: 0x0201_4100) == 0x80)
    // SENSE INTERRUPT STATUS acknowledges it and answers with ST0 and the cylinder.
    try send(&bus, [0x08])
    #expect(bus.interruptLevel == 0)
    #expect(try bus.readByte(at: 0x0201_4104) == 0xC0)
    #expect(try results(&bus, 2) == [0, 0])
    #expect(try bus.readByte(at: 0x0201_4104) == 0x80)
    // A drive that is not there: selected, the status says so; recalibrated, it never answers.
    try bus.writeByte(0x15, at: 0x0201_4102)
    #expect(try bus.readByte(at: 0x0201_4108) == 0x04)
    try send(&bus, [0x07, 1])
    try advance(&bus, microseconds: 300_000)
    #expect(bus.interruptLevel == 0)
    // The control byte's eject takes the selected drive's disk out.
    try bus.writeByte(0xC0, at: 0x0201_4108)
    #expect(bus.floppyHasMedia == true)
    try bus.writeByte(0x14, at: 0x0201_4102)
    try bus.writeByte(0xC0, at: 0x0201_4108)
    #expect(bus.floppyHasMedia == false)
    #expect(try bus.readByte(at: 0x0201_4108) == 0)
    // No drive on a machine built without one, or on the 68030 board.
    #expect(try NeXTBus(rom: floppyROM(), model: .m68040).floppyHasMedia == nil)
    #expect(try NeXTBus(rom: floppyROM(), model: .m68030, floppyDrive: true).floppyHasMedia == nil)
}

@Test func floppyDriveSeeksAndReadsSectorsThroughTheDMAChannel() throws {
    let image = diskImage()
    var bus = try startedBus(Media(data: image))
    // RECALIBRATE, then SEEK to cylinder 40: 40 steps of 3 ms.
    try send(&bus, [0x07, 0])
    #expect(try bus.readByte(at: 0x0201_4104) == 0x81) // drive 0 busy
    try advance(&bus, microseconds: 10)
    #expect(bus.interruptLevel == 3)
    try send(&bus, [0x08])
    #expect(try results(&bus, 2) == [0x20, 0])
    try send(&bus, [0x0F, 0, 40])
    try advance(&bus, microseconds: 119_990)
    #expect(bus.interruptLevel == 0)
    try advance(&bus, microseconds: 20)
    #expect(bus.interruptLevel == 3)
    try send(&bus, [0x08])
    #expect(try results(&bus, 2) == [0x20, 40])
    // READ DATA: cylinder 2, head 1, sectors 17 and 18. The implied seek takes 38 steps,
    // 114 ms; each sector an eighteenth of the disk's 200 ms turn, 11,111 µs.
    try setDMA(&bus, next: 0x0400_2000, limit: 0x0400_2400, toMemory: true)
    try send(&bus, [0x46, 4, 2, 1, 17, 2, 18, 0x1B, 0xFF])
    try advance(&bus, microseconds: 114_000 + 11_100)
    #expect(try bus.readLong(at: 0x0200_4010) == 0x0400_2000)
    try advance(&bus, microseconds: 20)
    #expect(try bus.readLong(at: 0x0200_4010) == 0x0400_2200)
    #expect(bus.interruptLevel == 0)
    try advance(&bus, microseconds: 11_110)
    let first = (2 * 2 + 1) * 18 + 16
    #expect(bus.ram[0x2000..<0x2400].elementsEqual(image[first * 512..<(first + 2) * 512]))
    // The channel is complete (level 6) and the controller has its result: the end of
    // the transfer is reported as "end of cylinder", with the sector after the last.
    #expect(try bus.readLong(at: 0x0200_7000) == 0x0400_0080)
    #expect(bus.interruptLevel == 6)
    #expect(try bus.readByte(at: 0x0201_4104) == 0xC0)
    #expect(try results(&bus, 7) == [0x44, 0x80, 0, 2, 1, 19, 2])
    #expect(try bus.readLong(at: 0x0200_7000) == 0x0400_0000)
    // READ ID tells where the head is.
    try send(&bus, [0x4A, 0])
    try advance(&bus, microseconds: 11_120)
    #expect(try results(&bus, 7) == [0, 0, 0, 2, 0, 19, 2])
}

@Test func floppyDriveReportsWhatItCannotRead() throws {
    var bus = try startedBus(Media(data: diskImage()))
    func read(_ parameters: [UInt8], after microseconds: Int = 11_120) throws -> [UInt8] {
        try send(&bus, [0x46] + parameters)
        try advance(&bus, microseconds: microseconds)
        return try results(&bus, 7)
    }
    // No room in the DMA channel: overrun.
    #expect(try read([0, 0, 0, 1, 2, 1, 0x1B, 0xFF]) == [0x40, 0x90, 0, 0, 0, 2, 2])
    // The controller without the DMA channel: the same.
    try setDMA(&bus, next: 0x0400_2000, limit: 0x0400_2200, toMemory: true)
    try bus.writeByte(0, at: 0x0201_4108)
    #expect(try read([0, 0, 0, 1, 2, 1, 0x1B, 0xFF]) == [0x40, 0x90, 0, 0, 0, 2, 2])
    try bus.writeByte(0x40, at: 0x0201_4108)
    // A sector past the track's last, a sector size other than 512, another head than
    // the one selected (ST0 also has the implied seek's "seek end"), a drive that is
    // not there.
    #expect(try read([0, 0, 0, 19, 2, 19, 0x1B, 0xFF]) == [0x60, 0x80, 0, 0, 0, 19, 2])
    #expect(try read([0, 0, 0, 1, 3, 1, 0x1B, 0xFF]) == [0x60, 0x04, 0, 0, 0, 1, 2])
    #expect(try read([0, 0, 1, 1, 2, 1, 0x1B, 0xFF]) == [0x60, 0, 0x10, 0, 0, 1, 2])
    #expect(try read([5, 0, 0, 1, 2, 1, 0x1B, 0xFF], after: 1_010) == [0x45, 0x04, 0, 0, 1, 0, 0])
    // The wrong data rate for the disk, and no disk at all.
    try bus.writeByte(2, at: 0x0201_4107)
    #expect(try read([0, 0, 0, 1, 2, 1, 0x1B, 0xFF]) == [0x60, 0x04, 0, 0, 0, 1, 2])
    try bus.insertFloppy(nil)
    #expect(try read([0, 0, 0, 1, 2, 1, 0x1B, 0xFF], after: 1_010) == [0x60, 0x04, 0, 0, 0, 1, 0])
    // A 720 KiB disk has 9 sectors a track at 250 kbit/s, twice as long each (22,222 µs),
    // and at that rate the steps are twice as far apart: 6 ms for the one cylinder.
    let small = diskImage(bytes: 737_280)
    try bus.insertFloppy(Media(data: small))
    try setDMA(&bus, next: 0x0400_2000, limit: 0x0400_2200, toMemory: true)
    #expect(try read([0, 1, 0, 9, 2, 9, 0x1B, 0xFF], after: 6_000 + 22_230) == [0x40, 0x80, 0, 1, 0, 10, 2])
    #expect(bus.ram[0x2000..<0x2200].elementsEqual(small[26 * 512..<27 * 512]))
    // An invalid command answers ST0 $80; one that is not modeled stops the machine.
    try send(&bus, [0x1F])
    try advance(&bus, microseconds: 1_010)
    #expect(try results(&bus, 1) == [0x80])
    #expect(throws: Floppy.Unsupported.command(0x10)) { try send(&bus, [0x10]) }
    #expect(throws: Floppy.Unsupported.pretrack(1)) { try send(&bus, [0x13, 0, 0x58, 1]) }
}

@Test func floppyDriveWritesAndFormatsItsImage() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-floppy-\(UUID().uuidString).img")
    try diskImage().write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var bus = try startedBus(Media(url: url, writable: true))
    #expect(try bus.readByte(at: 0x0201_4100) == 0x02) // not write-protected
    // WRITE DATA: cylinder 0, head 1, sector 2 from memory.
    let data = (0..<512).map { UInt8(truncatingIfNeeded: $0 * 5 + 7) }
    for (index, byte) in data.enumerated() { try bus.writeByte(byte, at: 0x0400_3000 + UInt32(index)) }
    try setDMA(&bus, next: 0x0400_3000, limit: 0x0400_3200, toMemory: false)
    try send(&bus, [0x45, 4, 0, 1, 2, 2, 2, 0x1B, 0xFF])
    try advance(&bus, microseconds: 22_230)
    #expect(try results(&bus, 7) == [0x44, 0x80, 0, 0, 1, 3, 2])
    var stored = try Data(contentsOf: url)
    #expect(Array(stored[19 * 512..<20 * 512]) == data)
    #expect(stored[18 * 512..<19 * 512] == diskImage()[18 * 512..<19 * 512])
    // FORMAT TRACK, two sectors of it: each is given its ID and comes out empty.
    for (index, byte) in [UInt8(0), 1, 1, 2, 0, 1, 2, 2].enumerated() { try bus.writeByte(byte, at: 0x0400_3000 + UInt32(index)) }
    try setDMA(&bus, next: 0x0400_3000, limit: 0x0400_3010, toMemory: false)
    try send(&bus, [0x4D, 4, 2, 2, 0x54, 0])
    try advance(&bus, microseconds: 44_450)
    #expect(try results(&bus, 7) == [0x04, 0, 0, 0, 1, 3, 2])
    stored = try Data(contentsOf: url)
    #expect(stored[18 * 512..<20 * 512] == Data(count: 1024))
    #expect(stored[20 * 512..<21 * 512] == diskImage()[20 * 512..<21 * 512])
    // A write-protected disk refuses both.
    try bus.insertFloppy(Media(url: url))
    #expect(try bus.readByte(at: 0x0201_4100) == 0)
    try send(&bus, [0x45, 4, 0, 1, 2, 2, 2, 0x1B, 0xFF])
    try advance(&bus, microseconds: 11_120)
    #expect(try results(&bus, 7) == [0x64, 0x02, 0, 0, 1, 2, 2])
    try send(&bus, [0x4D, 4, 2, 2, 0x54, 0])
    try advance(&bus, microseconds: 10)
    #expect(try results(&bus, 7) == [0x44, 0x02, 0, 0, 1, 1, 2])
}

@Test func machineChangesTheDiskInItsFloppyDrive() throws {
    let machine = try NeXTMachine(rom: floppyROM(), model: .m68040, floppyDrive: true)
    #expect(machine.hasMedia(in: .floppy) == false && machine.hasMedia(in: .cdROM) == nil)
    try machine.insert(Media(data: Data(count: 2_949_120)), in: .floppy)
    #expect(machine.hasMedia(in: .floppy) == true)
    #expect(throws: Floppy.ImageError.self) { try machine.insert(Media(data: Data(count: 512)), in: .floppy) }
    // The disk stays in the drive over a reset.
    try machine.reset()
    #expect(machine.hasMedia(in: .floppy) == true)
    try machine.insert(nil, in: .floppy)
    #expect(machine.hasMedia(in: .floppy) == false)
    #expect(try NeXTMachine(rom: floppyROM(), model: .m68040).hasMedia(in: .floppy) == nil)
}
