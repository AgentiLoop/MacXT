import Foundation
import Testing
@testable import EmulatorMedia

private func entry(count: Int, start: Int, length: Int, name: String, type: String) -> Data {
    var data = Data(count: 512)
    data.replaceSubrange(0..<2, with: Array("PM".utf8))
    func put(_ value: Int, at offset: Int) { for shift in 0..<4 { data[offset + shift] = UInt8(truncatingIfNeeded: value >> (24 - 8 * shift)) } }
    put(count, at: 4); put(start, at: 8); put(length, at: 12); put(length, at: 84); put(0x13, at: 88)
    data.replaceSubrange(16..<16 + name.utf8.count, with: Array(name.utf8))
    data.replaceSubrange(48..<48 + type.utf8.count, with: Array(type.utf8))
    return data
}

/// A disc as Mac OS 8.5's: a map in 512-byte sectors, the volume starting at sector 101.
private func sectorMapDisc() -> Data {
    var disc = Data(count: (101 + 40) * 512)
    disc.replaceSubrange(0..<2, with: Array("ER".utf8))
    disc.replaceSubrange(512..<1024, with: entry(count: 3, start: 1, length: 3, name: "Apple", type: "Apple_partition_map"))
    disc.replaceSubrange(1024..<1536, with: entry(count: 3, start: 101, length: 40, name: "Mac OS 8.5", type: "Apple_HFS"))
    disc.replaceSubrange(1536..<2048, with: entry(count: 3, start: 8, length: 92, name: "Macintosh", type: "Apple_Driver"))
    for sector in 0..<40 { disc.replaceSubrange((101 + sector) * 512..<(102 + sector) * 512, with: Data(repeating: UInt8(sector + 1), count: 512)) }
    for sector in 8..<100 { disc.replaceSubrange(sector * 512..<(sector + 1) * 512, with: Data(repeating: 0xD0, count: 512)) }
    return disc + Data(count: 2048 * 4)
}

@Test func aMapInSectorsBecomesOneInBlocksWithAlignedPartitions() throws {
    let disc = Media(data: sectorMapDisc())
    let view = try #require(disc.blockAlignedAppleMap())
    #expect(view.byteCount % 2048 == 0)
    let head = try #require(view.read(0..<4 * 2048))
    #expect(head[0..<2] == Data("ER".utf8))
    #expect(head[512..<514] != Data("PM".utf8))
    // Entries a block apart: the map, then the driver and the volume in start order, counted in blocks.
    func word(_ at: Int) -> Int { (0..<4).reduce(0) { $0 << 8 | Int(head[at + $1]) } }
    for (block, type) in [(1, "Apple_partition_map"), (2, "Apple_Driver"), (3, "Apple_HFS")] {
        #expect(head[block * 2048..<block * 2048 + 2] == Data("PM".utf8))
        #expect(String(decoding: head[block * 2048 + 48..<block * 2048 + 48 + type.utf8.count], as: UTF8.self) == type)
        #expect(word(block * 2048 + 4) == 3)
    }
    #expect(word(2048 + 8) == 1 && word(2048 + 12) == 3)
    let driverStart = word(2 * 2048 + 8), driverBlocks = word(2 * 2048 + 12)
    let volumeStart = word(3 * 2048 + 8), volumeBlocks = word(3 * 2048 + 12)
    #expect(driverStart == 4 && driverBlocks == (92 * 512 + 2047) / 2048)
    #expect(volumeStart == driverStart + driverBlocks && volumeBlocks == (40 * 512 + 2047) / 2048)
    // The volume's bytes are the disc's own, from the new block boundary.
    let volume = try #require(view.read(volumeStart * 2048..<volumeStart * 2048 + 40 * 512))
    #expect(volume == Data(disc.read(101 * 512..<141 * 512)!))
    #expect(try #require(view.read(volumeStart * 2048 + 40 * 512..<(volumeStart + volumeBlocks) * 2048)) == Data(count: volumeBlocks * 2048 - 40 * 512))
    // A read across pieces gives the same bytes as the pieces one by one.
    let across = try #require(view.read(volumeStart * 2048 - 100..<volumeStart * 2048 + 100))
    #expect(across[100...] == volume.prefix(100))
    #expect(view.read(view.byteCount..<view.byteCount + 1) == nil)
}

@Test func discsWithoutASectorMapAreLeftAlone() {
    // No map at all, a map in blocks already (also in sectors, as Mac OS 9's CDs have both), a volume that is not HFS.
    #expect(Media(data: Data(count: 64 * 1024)).blockAlignedAppleMap() == nil)
    var both = sectorMapDisc()
    both.replaceSubrange(2048..<2560, with: entry(count: 1, start: 0, length: 0, name: "", type: "Apple_Void"))
    #expect(Media(data: both).blockAlignedAppleMap() == nil)
    var other = sectorMapDisc()
    other.replaceSubrange(1024..<1536, with: entry(count: 3, start: 101, length: 40, name: "x", type: "Apple_UNIX_SVR2"))
    #expect(Media(data: other).blockAlignedAppleMap() == nil)
}
