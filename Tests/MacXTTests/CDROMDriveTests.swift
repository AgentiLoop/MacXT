import EmulatorMedia
import EmulatorMediaHost
import SCSITargetKit
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func disc(blocks: Int, extra: Int = 0) -> Media {
    Media(data: Data((0..<blocks * 2048 + extra).map { UInt8(truncatingIfNeeded: $0 / 2048 * 16 + $0 % 7) }))
}

private func sense(_ target: inout SCSITarget) -> [UInt8] {
    let data = target.execute([0x03, 0, 0, 0, 18, 0]).data
    return [data[2], data[12]]
}

@Test func cdROMDriveIdentifiesItselfAndIsNotReadyWhileEmpty() throws {
    var drive = try SCSITarget(cdROMDrive: nil)
    #expect(drive.isRemovable && !drive.hasMedia && !drive.writable)
    let inquiry = drive.execute([0x12, 0, 0, 0, 36, 0])
    #expect(inquiry.status == 0 && Array(inquiry.data[0..<5]) == [5, 0x80, 2, 2, 31])
    #expect(String(decoding: inquiry.data[8..<36], as: UTF8.self) == "MacXT   CD-ROM DRIVE    0001")
    // Every command that needs the disc: CHECK CONDITION, NOT READY.
    for command: [UInt8] in [[0, 0, 0, 0, 0, 0], [0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0], [0x08, 0, 0, 0, 1, 0],
                             [0x28, 0, 0, 0, 0, 0, 0, 0, 1, 0]] {
        #expect(drive.execute(command).status == 2)
        #expect(sense(&drive) == [2, 0x3A])
    }
    // MODE SENSE needs no disc: the drive's block length, of no blocks, and no pages.
    #expect(drive.execute([0x1A, 0, 0x3F, 0, 255, 0]).data == Data([11, 0, 0, 8, 0, 0, 0, 0, 0, 0, 8, 0]))
    // Starting, stopping and ejecting an empty drive succeed.
    for value: UInt8 in [0, 1, 2] { #expect(drive.execute([0x1B, 0, 0, 0, value, 0]).status == 0) }
}

@Test func cdROMDriveReadsTheDiscInItUntilItIsEjected() throws {
    var drive = try SCSITarget(cdROMDrive: disc(blocks: 3, extra: 100))
    #expect(drive.hasMedia && drive.blockCount == 3 && drive.blockSize == 2048)
    #expect(drive.execute([0, 0, 0, 0, 0, 0]).status == 0)
    #expect(Array(drive.execute([0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0]).data) == [0, 0, 0, 2, 0, 0, 8, 0])
    let block = drive.execute([0x28, 0, 0, 0, 0, 1, 0, 0, 1, 0])
    #expect(block.status == 0 && block.data.count == 2048 && Array(block.data[0..<8]) == [20, 21, 22, 16, 17, 18, 19, 20])
    #expect(drive.execute([0x28, 0, 0, 0, 0, 3, 0, 0, 1, 0]).status == 2) // past the last whole block
    #expect(sense(&drive) == [5, 0x21])
    #expect(drive.execute([0x2A, 0, 0, 0, 0, 0, 0, 0, 1, 0]).status == 2) // a disc is not written
    #expect(sense(&drive) == [7, 0x27])
    // Another disc takes its place.
    try drive.insert(disc(blocks: 5))
    #expect(drive.blockCount == 5)
    #expect(drive.execute([0, 0, 0, 0, 0, 0]).status == 2)
    #expect(sense(&drive) == [6, 0x28])
    #expect(drive.execute([0, 0, 0, 0, 0, 0]).status == 0)
    // START STOP UNIT with the eject bit, as NeXTSTEP sends for Disk > Eject.
    #expect(drive.execute([0x1B, 0, 0, 0, 2, 0]).status == 0)
    #expect(!drive.hasMedia && drive.execute([0, 0, 0, 0, 0, 0]).status == 2)
    #expect(sense(&drive) == [2, 0x3A])
    // Less than one block is no disc.
    #expect(throws: SCSITarget.ImageError.self) { try drive.insert(Media(data: Data(count: 2047))) }
    #expect(!drive.hasMedia)
}

@Test func fixedDisksKeepTheirImage() throws {
    var disk = try SCSITarget(image: Data(count: 4096), medium: .disk)
    #expect(!disk.isRemovable && disk.hasMedia)
    #expect(disk.execute([0x1B, 0, 0, 0, 2, 0]).status == 2) // no eject
    disk.eject()
    try disk.insert(disc(blocks: 1))
    #expect(disk.hasMedia && disk.blockCount == 8)
}

@Test func mediaReadsFilesInPlaceAndWritesOnlyWhereAllowed() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-media-\(UUID().uuidString).img")
    try Data((0..<5000).map { UInt8(truncatingIfNeeded: $0) }).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    let readOnly = try Media(url: url)
    #expect(readOnly.byteCount == 5000 && !readOnly.isWritable && readOnly.url == url)
    #expect(readOnly.read(4998..<5000).map(Array.init) == [134, 135])
    #expect(readOnly.read(4999..<5001) == nil && readOnly.read(-1..<1) == nil)
    #expect(!readOnly.write([1], at: 0))
    let writable = try Media(url: url, writable: true)
    #expect(writable.isWritable && writable.write([9, 8], at: 10) && !writable.write([1], at: 5000))
    #expect(readOnly.read(9..<13).map(Array.init) == [9, 9, 8, 12])
    #expect(throws: Media.MediaError.self) { try Media(url: url.appendingPathExtension("missing")) }
    try Data().write(to: url)
    #expect(throws: Media.MediaError.self) { try Media(url: url) }
}

/// A host device is read in whole device blocks. Set MACXT_RAW_DEVICE to a raw device
/// (for example of an image attached with `hdiutil attach -nomount`) and MACXT_RAW_IMAGE
/// to a file with the same content.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_RAW_DEVICE"] != nil))
func mediaReadsAHostDevice() throws {
    let env = ProcessInfo.processInfo.environment
    let device = try Media(url: URL(fileURLWithPath: #require(env["MACXT_RAW_DEVICE"])))
    let image = try Media(url: URL(fileURLWithPath: #require(env["MACXT_RAW_IMAGE"])))
    #expect(device.byteCount == image.byteCount && !device.isWritable)
    for range in [0..<1, 0..<2048, 511..<513, 2047..<6145, image.byteCount - 2048..<image.byteCount, image.byteCount - 3..<image.byteCount] {
        #expect(device.read(range) == image.read(range))
    }
    var drive = try SCSITarget(cdROMDrive: device)
    var reference = try SCSITarget(cdROMDrive: image)
    #expect(drive.blockCount == reference.blockCount)
    let last = UInt8(truncatingIfNeeded: drive.blockCount - 1), high = UInt8(truncatingIfNeeded: (drive.blockCount - 1) >> 8)
    #expect(drive.execute([0x28, 0, 0, 0, high, last, 0, 0, 1, 0]).data == reference.execute([0x28, 0, 0, 0, high, last, 0, 0, 1, 0]).data)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_RAW_CD"] != nil))
func mediaReadsRawMode1CDSectorsAsData() throws {
    let path = try #require(ProcessInfo.processInfo.environment["MACXT_RAW_CD"])
    let media = try Media(url: URL(fileURLWithPath: path))
    let descriptor = open(path, O_RDONLY)
    #expect(descriptor >= 0)
    defer { close(descriptor) }
    var block: UInt32 = 0, blocks: UInt64 = 0
    #expect(ioctl(descriptor, 0x4004_6418, &block) == 0 && block == 2352)
    #expect(ioctl(descriptor, 0x4008_6419, &blocks) == 0)
    #expect(media.byteCount == Int(blocks) * 2048 && !media.isWritable)
    var reference = Data()
    for sector in 0..<4 {
        var raw = [UInt8](repeating: 0, count: 2352)
        #expect(pread(descriptor, &raw, raw.count, off_t(sector * 2352)) == raw.count)
        #expect(raw[15] == 1)
        reference.append(contentsOf: raw[16..<2064])
    }
    for range in [0..<1, 0..<2048, 511..<513, 2047..<6145, 4096..<8192, 1..<1] {
        #expect(media.read(range) == reference.subdata(in: range))
    }
    var last = [UInt8](repeating: 0, count: 2352)
    #expect(pread(descriptor, &last, last.count, off_t((blocks - 1) * 2352)) == last.count)
    #expect(media.read(media.byteCount - 2048..<media.byteCount) == Data(last[16..<2064]))
    #expect(media.read(media.byteCount..<media.byteCount) == Data())
    #expect(media.read(media.byteCount..<media.byteCount + 1) == nil)
    var drive = try SCSITarget(cdROMDrive: media)
    #expect(drive.blockCount == Int(blocks))
    let reply = drive.execute([0x28, 0, 0, 0, 0, 0, 0, 0, 4, 0])
    #expect(reply.status == 0 && reply.data == reference)
}

@Test func hostDiscsAreWholeMediaWithARawDevice() {
    // No Mac is sure to have a disc in a drive; every Mac has a startup disk.
    let disks = HostDisc.inserted(mediaClasses: ["IOMedia"])
    #expect(disks.contains { $0.bsdName == "disk0" && $0.url.path == "/dev/rdisk0" && $0.byteCount > 0 })
    #expect(!disks.contains { $0.bsdName.dropFirst(4).contains("s") }) // no partitions
    #expect(HostDisc.inserted(mediaClasses: []).isEmpty)
}

@Test func machineChangesTheDiscInItsDrive() throws {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x102, with: [0x60, 0xFE])
    let machine = try NeXTMachine(rom: rom, model: .m68040,
                                  scsiTargets: [0: SCSITarget(image: Data(count: 512), medium: .disk), 1: SCSITarget(cdROMDrive: nil)])
    #expect(machine.hasMedia(in: .cdROM) == false)
    try machine.insert(disc(blocks: 2), in: .cdROM)
    #expect(machine.hasMedia(in: .cdROM) == true && machine.bus[scsiTarget: 1]?.blockCount == 2)
    #expect(throws: SCSITarget.ImageError.self) { try machine.insert(Media(data: Data(count: 1)), in: .cdROM) }
    #expect(machine.hasMedia(in: .cdROM) == true)
    try machine.insert(nil, in: .cdROM)
    #expect(machine.hasMedia(in: .cdROM) == false)
    // A machine without the drive has nothing to change.
    let plain = try NeXTMachine(rom: rom, model: .m68040)
    #expect(plain.hasMedia(in: .cdROM) == nil)
    try plain.insert(disc(blocks: 2), in: .cdROM)
    #expect(plain.hasMedia(in: .cdROM) == nil)
}
