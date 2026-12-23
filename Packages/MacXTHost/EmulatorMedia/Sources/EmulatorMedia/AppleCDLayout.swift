// An Apple partition map on a CD whose entries are counted in 512-byte sectors, laid out the way a
// CD's own is: entries a block (2048 bytes) apart, counted in blocks, partitions on block boundaries.
// NeXTSTEP's mac.fs reads a CD in blocks, so without this it finds no Macintosh volume on a disc
// mastered with the hard disk form of the map (Mac OS 8.5's, for one). Inside Macintosh: Devices
// (the Driver Descriptor Map and the partition map), and measured: NeXTSTEP 3.3 mounts the
// volume of such a disc once the map is rewritten, and not before.
import Foundation

extension Media {
    /// A view of this CD with its Apple partition map rewritten in blocks, or nil when it has none
    /// in sectors, has one in blocks already, or is not a disc with a map at all.
    public func blockAlignedAppleMap() -> Media? {
        let sector = PartitionEntry.sector, block = 2048
        guard byteCount >= 4 * block, let head = read(0..<min(byteCount, 64 << 10)), head.starts(with: "ER".utf8),
              let first = PartitionEntry(in: head, at: sector), PartitionEntry(in: head, at: block) == nil,
              (1...head.count / sector - 1).contains(first.mapEntries) else { return nil }
        let entries = (1...first.mapEntries).map { PartitionEntry(in: head, at: $0 * sector) }
        guard entries.allSatisfy({ $0 != nil }) else { return nil }
        let used = entries.compactMap { $0 }.filter { $0.length > 0 && $0.type != "Apple_Free" && $0.type != "Apple_Void" }
        guard used.contains(where: { $0.type == "Apple_HFS" }) else { return nil }

        // The map's own entry, then the others as they lie on the disc.
        let (maps, partitions) = (used.filter(\.isMap), used.filter { !$0.isMap }.sorted { $0.start < $1.start })
        var pieces: [LaidOutStore.Piece] = [.bytes(head.prefix(sector)), .zeros(block - sector)]
        for entry in maps { pieces += [.bytes(entry.placed(at: 1, blocks: used.count, of: used.count)), .zeros(block - sector)] }
        var next = 1 + used.count, contents: [LaidOutStore.Piece] = []
        for entry in partitions {
            let bytes = entry.length * sector, blocks = (bytes + block - 1) / block
            pieces += [.bytes(entry.placed(at: next, blocks: blocks, of: used.count)), .zeros(block - sector)]
            contents += [.source(entry.start * sector..<entry.start * sector + bytes), .zeros(blocks * block - bytes)]
            next += blocks
        }
        return Media(pieces: pieces + contents, over: self)
    }
}

/// An entry of an Apple partition map (Inside Macintosh: Devices, "Partition Map Entry Record").
private struct PartitionEntry {
    static let sector = 512
    private let record: Data
    /// pmMapBlkCnt, pmPyPartStart, pmPartBlkCnt and pmParType.
    let mapEntries: Int, start: Int, length: Int
    let type: String

    var isMap: Bool { type == "Apple_partition_map" }

    /// Nil if none begins at `offset` ("PM").
    init?(in map: Data, at offset: Int) {
        guard offset + Self.sector <= map.count, map[offset] == 0x50, map[offset + 1] == 0x4D else { return nil }
        let record = map.subdata(in: offset..<offset + Self.sector)
        func long(_ offset: Int) -> Int { record[offset..<offset + 4].reduce(0) { $0 << 8 | Int($1) } }
        (mapEntries, start, length) = (long(4), long(8), long(12))
        type = String(decoding: record[48..<80].prefix { $0 != 0 }, as: UTF8.self)
        self.record = record
    }

    /// The entry with another place on the disc, in blocks, all of it data.
    func placed(at start: Int, blocks: Int, of mapEntries: Int) -> Data {
        var record = record
        for (offset, value) in [(4, mapEntries), (8, start), (12, blocks), (80, 0), (84, blocks)] {
            withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).bigEndian) { record.replaceSubrange(offset..<offset + 4, with: $0) }
        }
        return record
    }
}
