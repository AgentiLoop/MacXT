import Foundation
import Testing
@testable import EmulatorMedia

private func word(_ d: Data, _ at: Int) -> Int { Int(d[at]) << 8 | Int(d[at + 1]) }
private func long(_ d: Data, _ at: Int) -> Int { word(d, at) << 16 | word(d, at + 2) }

@Test func hfsFloppiesHaveTheirStructures() throws {
    for bytes in [737_280, 1_474_560, 2_949_120] {
        let disk = try HFSVolume.image(bytes: bytes, name: "Exchange")
        #expect(disk.count == bytes)
        let mdb = disk.subdata(in: 1024..<1536)
        #expect(word(mdb, 0) == 0x4244)
        #expect(disk.subdata(in: bytes - 1024..<bytes - 512) == mdb)          // alternate MDB
        #expect(mdb[36] == 8 && String(decoding: mdb[37..<45], as: UTF8.self) == "Exchange")
        let blockSize = long(mdb, 20), first = word(mdb, 28), count = word(mdb, 18)
        #expect(blockSize == 512 && word(mdb, 14) == 3)
        #expect(first * 512 + count * blockSize <= bytes - 1024)
        let catalogBlocks = word(mdb, 152), extentsBlocks = word(mdb, 136)
        #expect(word(mdb, 34) == count - catalogBlocks - extentsBlocks)
        #expect(long(mdb, 146) == catalogBlocks * blockSize && long(mdb, 130) == extentsBlocks * blockSize)

        // Catalog header node: depth 1, root and only leaf node 1, two records, node size 512.
        let catalog = first * 512 + word(mdb, 150) * blockSize
        #expect(disk[catalog + 8] == 1 && word(disk, catalog + 10) == 3)
        let header = catalog + 14
        #expect(word(disk, header) == 1 && long(disk, header + 2) == 1 && long(disk, header + 6) == 2)
        #expect(word(disk, header + 18) == 512 && word(disk, header + 20) == 37)
        #expect(disk[catalog + 248] == 0xC0)                                    // nodes 0 and 1 used

        // The leaf: root folder (parent 1, ID 2) then its thread (key parent 2, back to 1).
        let leaf = catalog + 512
        #expect(disk[leaf + 8] == 0xFF && disk[leaf + 9] == 1 && word(disk, leaf + 10) == 2)
        let folder = leaf + word(disk, leaf + 510), thread = leaf + word(disk, leaf + 508)
        #expect(long(disk, folder + 2) == 1 && disk[folder + 6] == 8)
        #expect(disk[folder + 16] == 1 && long(disk, folder + 16 + 6) == 2)
        #expect(long(disk, thread + 2) == 2 && disk[thread + 6] == 0)
        #expect(disk[thread + 8] == 3 && long(disk, thread + 8 + 10) == 1)
        #expect(word(disk, leaf + 506) == thread - leaf + 8 + 46)                // free space

        // Extents file: an empty tree, its header node alone in use.
        let extents = first * 512 + word(mdb, 134) * blockSize
        #expect(disk[extents + 8] == 1 && long(disk, extents + 14 + 6) == 0 && disk[extents + 248] == 0x80)
        // Bitmap: exactly the B-tree files' blocks.
        let used = catalogBlocks + extentsBlocks
        #expect(disk[1536] == 0xFF && disk[1536 + used / 8] == UInt8(0xFF00 >> (used % 8) & 0xFF))
    }
    #expect(throws: HFSVolume.FormatError.self) { _ = try HFSVolume.image(bytes: 1000) }
    #expect(throws: HFSVolume.FormatError.self) { _ = try HFSVolume.image(bytes: 1_474_560, name: "a:b") }
}
