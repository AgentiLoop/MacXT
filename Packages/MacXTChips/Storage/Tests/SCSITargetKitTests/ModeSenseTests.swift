import EmulatorMedia
import Foundation
import SCSITargetKit
import Testing

private func sense(_ target: inout SCSITarget) -> [UInt8] {
    let data = target.execute([3, 0, 0, 0, 18, 0]).data
    return [data[2], data[12]]
}

private func withWritableDisk(blocks: Int, _ body: (inout SCSITarget) throws -> Void) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data(count: blocks * 512).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var target = try SCSITarget(writableDisk: url)
    try body(&target)
}

// The three requests the guests were measured to give a hard disk (CLEANROOM_SPEC.md 6.1), on
// the 1 GiB disk they were given to.
@Test func modeSenseAsTheGuestsAskIt() throws {
    try withWritableDisk(blocks: 2_097_152) { disk in
        let descriptor: [UInt8] = [0, 0x20, 0, 0, 0, 0, 2, 0]
        // The kernels, when they find the disk: no page, room for 60 bytes.
        #expect([UInt8](disk.execute([0x1A, 0, 0, 0, 0x3C, 0]).data) == [11, 0, 0, 8] + descriptor)
        // The kernels for `disk` and the installer, room for 36; `scsimodes`, room for 255.
        let format: [UInt8] = [3, 22, 0, 0, 0, 0, 0, 0, 0, 0, 0, 64, 2, 0, 0, 1, 0, 0, 0, 0, 0x80, 0, 0, 0]
        let geometry: [UInt8] = [4, 22, 0, 0x20, 0, 4, 0, 0x20, 0, 0, 0x20, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x0E, 0x10, 0, 0]
        for room: UInt8 in [0x24, 0xFF] {
            #expect([UInt8](disk.execute([0x1A, 0, 3, 0, room, 0]).data) == [35, 0, 0, 8] + descriptor + format)
            #expect([UInt8](disk.execute([0x1A, 0, 4, 0, room, 0]).data) == [35, 0, 0, 8] + descriptor + geometry)
        }
    }
}

@Test func modeSenseGeometryIsWhatNeXTsDriverAssumes() throws {
    // 32 sectors of 1024 bytes a track, 4 tracks a cylinder: 256 blocks of 512 bytes.
    for (blocks, cylinders) in [(1, 1), (255, 1), (256, 1), (257, 2), (409_600, 1600), (409_677, 1601)] {
        try withWritableDisk(blocks: blocks) { disk in
            let format = [UInt8](disk.execute([0x1A, 8, 3, 0, 255, 0]).data)
            #expect(format.count == 28 && Array(format[14..<18]) == [0, 64, 2, 0])
            let geometry = [UInt8](disk.execute([0x1A, 8, 4, 0, 255, 0]).data)
            let count = Int(geometry[6]) << 16 | Int(geometry[7]) << 8 | Int(geometry[8])
            #expect(geometry.count == 28 && count == cylinders && geometry[9] == 4)
            #expect(count * 4 * 64 >= blocks)                       // every block lies on a cylinder
            #expect(Array(geometry[10..<13]) == Array(geometry[6..<9]))     // no write precompensation
            #expect(Array(geometry[13..<16]) == Array(geometry[6..<9]))     // no reduced write current
            #expect(Array(geometry[24..<26]) == [0x0E, 0x10])               // 3600 turns a minute
        }
    }
}

@Test func modeSenseHeaderAndBlockDescriptor() throws {
    try withWritableDisk(blocks: 129) { disk in
        // DBD: no descriptor. The mode data length counts what follows it.
        #expect([UInt8](disk.execute([0x1A, 8, 0, 0, 255, 0]).data) == [3, 0, 0, 0])
        #expect([UInt8](disk.execute([0x1A, 0, 0, 0, 255, 0]).data) == [11, 0, 0, 8, 0, 0, 0, 129, 0, 0, 2, 0])
        // All pages: ascending. The length is the whole list's whatever the room.
        let all = [UInt8](disk.execute([0x1A, 0, 0x3F, 0, 255, 0]).data)
        #expect(all.count == 4 + 8 + 24 + 24 && all[0] == 59 && all[12] == 3 && all[36] == 4)
        for room in 0...255 {
            #expect(disk.execute([0x1A, 0, 0x3F, 0, UInt8(room), 0]).data == Data(all.prefix(room)))
        }
    }
    // A disk that cannot be written says so; a CD-ROM has no such bit and no pages.
    var readOnly = try SCSITarget(image: Data(count: 129 * 512), medium: .disk)
    #expect([UInt8](readOnly.execute([0x1A, 0, 0, 0, 255, 0]).data) == [11, 0, 0x80, 8, 0, 0, 0, 129, 0, 0, 2, 0])
    var disc = try SCSITarget(cdROMDrive: Media(data: Data(count: 129 * 2048)))
    #expect([UInt8](disc.execute([0x1A, 0, 0x3F, 0, 255, 0]).data) == [11, 0, 0, 8, 0, 0, 0, 129, 0, 0, 8, 0])
    for page: UInt8 in [1, 3, 4, 0x0D, 0x0E] {
        #expect(disc.execute([0x1A, 0, page, 0, 255, 0]).status == 2)
        #expect(sense(&disc) == [5, 0x24])
    }
    // A drive with no disc still answers: the block length it reads, of no blocks.
    disc.eject()
    #expect([UInt8](disc.execute([0x1A, 0, 0, 0, 255, 0]).data) == [11, 0, 0, 8, 0, 0, 0, 0, 0, 0, 8, 0])
}

@Test func modeSensePageControlAndRefusals() throws {
    try withWritableDisk(blocks: 4096) { disk in
        let current = [UInt8](disk.execute([0x1A, 8, 0x3F, 0, 255, 0]).data)
        // Default values are the current ones; changeable values a mask of nothing.
        #expect([UInt8](disk.execute([0x1A, 8, 0x80 | 0x3F, 0, 255, 0]).data) == current)
        let mask = [UInt8](disk.execute([0x1A, 8, 0x40 | 0x3F, 0, 255, 0]).data)
        #expect(mask == [51, 0, 0, 0, 3, 22] + [UInt8](repeating: 0, count: 22) + [4, 22] + [UInt8](repeating: 0, count: 22))
        // Saved values: there are none, whatever the page.
        for page: UInt8 in [0, 3, 4, 0x3F, 0x10] {
            #expect(disk.execute([0x1A, 0, 0xC0 | page, 0, 255, 0]).status == 2)
            #expect(sense(&disk) == [5, 0x39])
        }
        // Pages the disk does not have, and reserved bits.
        for page: UInt8 in 1...0x3E where page != 3 && page != 4 {
            #expect(disk.execute([0x1A, 0, page, 0, 255, 0]).status == 2)
            #expect(sense(&disk) == [5, 0x24])
        }
        for cdb: [UInt8] in [[0x1A, 1, 3, 0, 255, 0], [0x1A, 0x10, 3, 0, 255, 0], [0x1A, 0, 3, 1, 255, 0]] {
            #expect(disk.execute(cdb).status == 2)
            #expect(sense(&disk) == [5, 0x24])
        }
        // A copy asked something else does not disturb the original.
        var copy = disk
        _ = copy.execute([0x1A, 8, 3, 0, 2, 0])
        #expect([UInt8](disk.execute([0x1A, 8, 0x3F, 0, 255, 0]).data) == current)
    }
}

@Test func modeSenseBlockCountThatDoesNotFitIsAllBlocks() throws {
    // 2^24 blocks do not fit the descriptor's three bytes: 0, "all of the unit's blocks".
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    #expect(FileManager.default.createFile(atPath: url.path, contents: nil))
    defer { try? FileManager.default.removeItem(at: url) }
    let file = try FileHandle(forWritingTo: url)
    try file.truncate(atOffset: UInt64(1 << 24) * 512)
    try file.close()
    var disk = try SCSITarget(writableDisk: url)
    #expect([UInt8](disk.execute([0x1A, 0, 0, 0, 255, 0]).data) == [11, 0, 0, 8, 0, 0, 0, 0, 0, 0, 2, 0])
    let geometry = [UInt8](disk.execute([0x1A, 8, 4, 0, 255, 0]).data)
    #expect(Array(geometry[6..<10]) == [1, 0, 0, 4])
}
