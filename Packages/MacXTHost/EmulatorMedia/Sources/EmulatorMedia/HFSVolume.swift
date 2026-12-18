// Empty HFS (Mac OS Standard) volumes for new floppy disk images, from Inside Macintosh:
// Files, chapter 2 "Data Organization on Volumes": logical blocks 0-1 boot blocks (zero:
// not a startup disk), block 2 the master directory block, the volume bitmap from block 3,
// then the allocation blocks, with a copy of the MDB in the second-to-last block. The
// extents overflow file is an empty B-tree; the catalog file holds the root directory's
// record and its thread record. All integers big-endian.
// Manual: Apple, Inside Macintosh: Files, chapter 2 (as above). Not in this module's
//   CLEANROOM_SPEC.md or CLEANROOM_II.md: the layout is wholly the manual's.

import Foundation

public enum HFSVolume {
    public enum FormatError: Error, LocalizedError {
        case badSize, badName
        public var errorDescription: String? {
            switch self {
            case .badSize: return "An HFS volume needs a whole number of 512-byte blocks, at least 64 of them."
            case .badName: return "An HFS volume name is 1 to 27 characters of Mac Roman text without a colon."
            }
        }
    }

    static let block = 512
    static let nodeSize = 512
    static let rootParent: UInt32 = 1, rootFolder: UInt32 = 2, firstFreeID: UInt32 = 16

    /// A complete empty volume of `bytes` bytes named `name`.
    public static func image(bytes: Int, name: String = "Untitled", created: Date = Date()) throws -> Data {
        guard bytes % block == 0, bytes / block >= 64 else { throw FormatError.badSize }
        guard let encodedName = name.data(using: .macOSRoman), (1...27).contains(encodedName.count),
              !encodedName.contains(UInt8(ascii: ":")) else { throw FormatError.badName }
        let volumeName = [UInt8](encodedName)
        let sectors = bytes / block

        // At most 65,535 allocation blocks, each a multiple of 512 bytes.
        let perBlock = (sectors - 6 + 65_534) / 65_535
        let blockSize = perBlock * block
        var bitmapSectors = 1
        var count = 0
        while true {
            count = (sectors - 3 - bitmapSectors - 2) / perBlock
            if (count + 4095) / 4096 <= bitmapSectors { break }
            bitmapSectors += 1
        }
        let firstSector = 3 + bitmapSectors

        // Each B-tree file a whole number of allocation blocks, at least four nodes.
        let treeBytes = max(4 * nodeSize, (sectors / 256) * block)
        let treeBlocks = (treeBytes + blockSize - 1) / blockSize
        let treeSize = treeBlocks * blockSize
        let nodes = treeSize / nodeSize
        let extentsStart = 0, catalogStart = treeBlocks
        let used = 2 * treeBlocks
        guard used < count else { throw FormatError.badSize }

        let date = UInt32(truncatingIfNeeded: Int64(created.timeIntervalSince1970) + 2_082_844_800
                          + Int64(TimeZone.current.secondsFromGMT(for: created)))
        var disk = Data(count: bytes)

        // Master directory block.
        var mdb = [UInt8](repeating: 0, count: block)
        put16(&mdb, 0, 0x4244)                          // drSigWord "BD"
        put32(&mdb, 2, date)                            // drCrDate
        put32(&mdb, 6, date)                            // drLsMod
        put16(&mdb, 10, 0x0100)                         // drAtrb: unmounted cleanly
        put16(&mdb, 14, 3)                              // drVBMSt
        put16(&mdb, 18, UInt16(count))                  // drNmAlBlks
        put32(&mdb, 20, UInt32(blockSize))              // drAlBlkSiz
        put32(&mdb, 24, UInt32(4 * blockSize))          // drClpSiz
        put16(&mdb, 28, UInt16(firstSector))            // drAlBlSt
        put32(&mdb, 30, firstFreeID)                    // drNxtCNID
        put16(&mdb, 34, UInt16(count - used))           // drFreeBks
        mdb[36] = UInt8(volumeName.count)               // drVN
        mdb.replaceSubrange(37..<37 + volumeName.count, with: volumeName)
        put32(&mdb, 74, UInt32(treeSize))               // drXTClpSiz
        put32(&mdb, 78, UInt32(treeSize))               // drCTClpSiz
        put32(&mdb, 130, UInt32(treeSize))              // drXTFlSize
        put16(&mdb, 134, UInt16(extentsStart))          // drXTExtRec, first extent
        put16(&mdb, 136, UInt16(treeBlocks))
        put32(&mdb, 146, UInt32(treeSize))              // drCTFlSize
        put16(&mdb, 150, UInt16(catalogStart))          // drCTExtRec, first extent
        put16(&mdb, 152, UInt16(treeBlocks))
        disk.replaceSubrange(2 * block..<3 * block, with: mdb)
        disk.replaceSubrange((sectors - 2) * block..<(sectors - 1) * block, with: mdb)

        // Volume bitmap: the two B-tree files' blocks in use, most significant bit first.
        var bitmap = [UInt8](repeating: 0, count: bitmapSectors * block)
        for number in 0..<used { bitmap[number / 8] |= 0x80 >> UInt8(number % 8) }
        disk.replaceSubrange(3 * block..<firstSector * block, with: bitmap)

        // Extents overflow file: a header node only.
        let extents = headerNode(depth: 0, root: 0, records: 0, firstLeaf: 0, lastLeaf: 0,
                                 keyLength: 7, nodes: nodes, usedNodes: 1)
        let extentsOffset = (firstSector + extentsStart * perBlock) * block
        disk.replaceSubrange(extentsOffset..<extentsOffset + nodeSize, with: extents)

        // Catalog file: header node, then one leaf with the root folder and its thread.
        let catalog = headerNode(depth: 1, root: 1, records: 2, firstLeaf: 1, lastLeaf: 1,
                                 keyLength: 37, nodes: nodes, usedNodes: 2)
        var folder = catalogKey(parent: rootParent, name: volumeName)
        var record = [UInt8](repeating: 0, count: 70)   // cdrDirRec
        record[0] = 1                                   // cdrType: directory
        put32(&record, 6, rootFolder)                   // dirDirID
        put32(&record, 10, date)                        // dirCrDat
        put32(&record, 14, date)                        // dirMdDat
        folder += record
        var thread = catalogKey(parent: rootFolder, name: [])
        var threadRecord = [UInt8](repeating: 0, count: 46) // cdrThdRec
        threadRecord[0] = 3                             // cdrType: directory thread
        put32(&threadRecord, 10, rootParent)            // thdParID
        threadRecord[14] = UInt8(volumeName.count)      // thdCName
        threadRecord.replaceSubrange(15..<15 + volumeName.count, with: volumeName)
        thread += threadRecord
        let leaf = node(kind: 0xFF, height: 1, records: [folder, thread])
        let catalogOffset = (firstSector + catalogStart * perBlock) * block
        disk.replaceSubrange(catalogOffset..<catalogOffset + nodeSize, with: catalog)
        disk.replaceSubrange(catalogOffset + nodeSize..<catalogOffset + 2 * nodeSize, with: leaf)
        return disk
    }

    /// A leaf catalog key: key length, reserved byte, parent ID, name; padded to an even size.
    static func catalogKey(parent: UInt32, name: [UInt8]) -> [UInt8] {
        var key: [UInt8] = [UInt8(6 + name.count), 0]
        key += bytes32(parent) + [UInt8(name.count)] + name
        if key.count % 2 == 1 { key.append(0) }
        return key
    }

    /// Node 0 of a B-tree file: header record, reserved record, map record.
    static func headerNode(depth: UInt16, root: UInt32, records: UInt32, firstLeaf: UInt32, lastLeaf: UInt32,
                           keyLength: UInt16, nodes: Int, usedNodes: Int) -> [UInt8] {
        var header = [UInt8](repeating: 0, count: 106)
        put16(&header, 0, depth)                        // bthDepth
        put32(&header, 2, root)                         // bthRoot
        put32(&header, 6, records)                      // bthNRecs
        put32(&header, 10, firstLeaf)                   // bthFNode
        put32(&header, 14, lastLeaf)                    // bthLNode
        put16(&header, 18, UInt16(nodeSize))            // bthNodeSize
        put16(&header, 20, keyLength)                   // bthKeyLen
        put32(&header, 22, UInt32(nodes))               // bthNNodes
        put32(&header, 26, UInt32(nodes - usedNodes))   // bthFree
        var map = [UInt8](repeating: 0, count: nodeSize - 14 - 106 - 128 - 8)
        for number in 0..<usedNodes { map[number / 8] |= 0x80 >> UInt8(number % 8) }
        return node(kind: 1, height: 0, records: [header, [UInt8](repeating: 0, count: 128), map])
    }

    /// A node: descriptor, records in order, and their offsets from the end backwards.
    static func node(kind: UInt8, height: UInt8, records: [[UInt8]]) -> [UInt8] {
        var node = [UInt8](repeating: 0, count: nodeSize)
        node[8] = kind                                  // ndType
        node[9] = height                                // ndNHeight
        put16(&node, 10, UInt16(records.count))         // ndNRecs
        var offset = 14
        for (index, record) in records.enumerated() {
            put16(&node, nodeSize - 2 * (index + 1), UInt16(offset))
            node.replaceSubrange(offset..<offset + record.count, with: record)
            offset += record.count
        }
        put16(&node, nodeSize - 2 * (records.count + 1), UInt16(offset))   // free space
        return node
    }

    static func bytes32(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
    }
    static func put16(_ bytes: inout [UInt8], _ at: Int, _ value: UInt16) {
        bytes[at] = UInt8(value >> 8)
        bytes[at + 1] = UInt8(truncatingIfNeeded: value)
    }
    static func put32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
        bytes.replaceSubrange(at..<at + 4, with: bytes32(value))
    }
}
