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
        let block = 2048, entrySize = 512
        guard byteCount >= 4 * block, let head = read(0..<min(byteCount, 64 * 1024)),
              head[head.startIndex] == 0x45, head[head.startIndex + 1] == 0x52,            // "ER"
              Self.isEntry(head, at: entrySize), !Self.isEntry(head, at: block) else { return nil }
        let count = Int(Self.word(head, at: entrySize + 4))
        guard (1...(head.count / entrySize - 1)).contains(count) else { return nil }
        struct Part { var entry: Data; var start: Int; var length: Int; var type: String }
        var parts: [Part] = []
        for index in 1...count {
            guard Self.isEntry(head, at: index * entrySize) else { return nil }
            let entry = head.subdata(in: head.startIndex + index * entrySize..<head.startIndex + (index + 1) * entrySize)
            let type = String(decoding: entry[entry.startIndex + 48..<entry.startIndex + 80].prefix { $0 != 0 }, as: UTF8.self)
            let start = Int(Self.word(entry, at: 8)), length = Int(Self.word(entry, at: 12))
            guard length > 0, type != "Apple_Free", type != "Apple_Void" else { continue }
            parts.append(Part(entry: entry, start: start, length: length, type: type))
        }
        guard parts.contains(where: { $0.type == "Apple_HFS" }) else { return nil }
        let map = parts.filter { $0.type == "Apple_partition_map" }
        let others = parts.filter { $0.type != "Apple_partition_map" }.sorted { $0.start < $1.start }
        let kept = map + others
        var layout: [Piece] = [.bytes(Data(head.prefix(entrySize)) + Data(count: block - entrySize))]
        var next = kept.count + 1
        var entries: [Data] = []
        var places: [(entry: Part, block: Int, blocks: Int)] = []
        for part in kept {
            if part.type == "Apple_partition_map" {
                places.append((part, 1, kept.count))
            } else {
                places.append((part, next, (part.length * entrySize + block - 1) / block))
                next += places.last!.blocks
            }
        }
        for place in places {
            var entry = place.entry.entry
            func put(_ value: Int, at offset: Int) {
                for shift in 0..<4 { entry[entry.startIndex + offset + shift] = UInt8(truncatingIfNeeded: value >> (24 - 8 * shift)) }
            }
            put(kept.count, at: 4); put(place.block, at: 8); put(place.blocks, at: 12)
            put(0, at: 80); put(place.blocks, at: 84)
            entries.append(entry + Data(count: block - entrySize))
        }
        for entry in entries { layout.append(.bytes(entry)) }
        for place in places where place.entry.type != "Apple_partition_map" {
            let source = place.entry.start * entrySize
            let wanted = place.entry.length * entrySize
            let available = max(0, min(wanted, byteCount - source))
            if available > 0 { layout.append(.source(source..<source + available)) }
            let padding = place.blocks * block - available
            if padding > 0 { layout.append(.bytes(Data(count: padding))) }
        }
        return Media(layout: layout, over: self)
    }

    private static func isEntry(_ data: Data, at offset: Int) -> Bool {
        data.count >= offset + 2 && data[data.startIndex + offset] == 0x50 && data[data.startIndex + offset + 1] == 0x4D   // "PM"
    }

    private static func word(_ data: Data, at offset: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 << 8 | UInt32(data[data.startIndex + offset + $1]) }
    }
}
