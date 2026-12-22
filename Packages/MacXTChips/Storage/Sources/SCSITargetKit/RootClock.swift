// MacXT's own, no part of a SCSI target: NeXTSTEP does not trust the hardware clock when it is
// far from the time its root file system was last written. A read that contains the root
// superblock is given a recent time; the medium is never changed. CLEANROOM_II.md, 4.6.

import EmulatorMedia
import Foundation

struct RootClock {
    /// Where the root file system's superblock lies on the medium, once that was looked for.
    private enum Superblock { case notSought, absent, at(Int) }

    /// The label's part of the medium: a write there may move the root.
    private static let labelBytes = 1024
    private static let superblockBytes = 1376
    private static let timeOffset = 32, magicOffset = 1372, magic = 0x0001_1954
    /// Sixty days, in seconds: the farthest a stored time may be from the clock.
    private static let tolerance = 5_184_000

    private var superblock = Superblock.notSought

    mutating func forget() { superblock = .notSought }

    mutating func noteWrite(at offset: Int) {
        if offset < Self.labelBytes { forget() }
    }

    mutating func adjust(_ data: inout Data, readFrom offset: Int, of media: Media, to now: Int) {
        if case .notSought = superblock { superblock = Self.find(on: media).map { .at($0) } ?? .absent }
        guard case let .at(place) = superblock, place >= offset, place + Self.superblockBytes <= offset + data.count else { return }
        let start = place - offset
        guard data.number(at: start + Self.magicOffset) == Self.magic,
              abs(data.number(at: start + Self.timeOffset) - now) > Self.tolerance else { return }
        var recent: [UInt8] = []
        recent.append(bigEndian: now - 60, bytes: 4)
        data.replaceSubrange((start + Self.timeOffset)..<(start + Self.timeOffset + 4), with: recent)
    }

    /// By way of the disk label: sector size, front porch, the letter of the root partition and
    /// that partition's base; the superblock is 8 KiB into the partition.
    private static func find(on media: Media) -> Int? {
        guard media.byteCount >= 512, let label = media.read(0..<min(labelBytes, media.byteCount)),
              ["NeXT", "dlV2", "dlV3"].contains(where: { label.starts(with: $0.utf8) }) else { return nil }
        let sectorBytes = label.number(at: 92), partition = Int(label[188]) - Int(UInt8(ascii: "a"))
        guard [512, 1024, 2048, 4096].contains(sectorBytes), (0...7).contains(partition) else { return nil }
        let entry = 190 + 46 * partition
        guard entry + 4 <= label.count else { return nil }
        let frontPorch = Int(label[112]) << 8 | Int(label[113]), base = label.number(at: entry)
        let place = (frontPorch + base) * sectorBytes + 8192
        return base >= 0 && place <= media.byteCount - superblockBytes ? place : nil
    }
}

private extension Data {
    /// A signed 32-bit number, most significant byte first.
    func number(at offset: Int) -> Int {
        Int(Int32(bitPattern: self[offset..<(offset + 4)].reduce(0) { $0 << 8 | UInt32($1) }))
    }
}
