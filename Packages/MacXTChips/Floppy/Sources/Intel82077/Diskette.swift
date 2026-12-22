// A 3.5-inch disk and the drive it goes in. Manual: the drive table of Intel's 82077SL data sheet
// (section 9) for the data rates; the media codes: NeXT's bsd/dev/fd_extern.h (FD_MID_...).
// CLEANROOM_SPEC.md, 3.1 and 3.9.

import EmulatorMedia

/// The three kinds of disk: 80 cylinders of two sides with 9, 18 or 36 sectors of 512 bytes a
/// track. The raw value is the number of sectors.
enum Density: Int, CaseIterable {
    case double = 9, high = 18, extra = 36

    static let cylinders = 80
    static let sectorBytes = 512

    init?(byteCount: Int) {
        guard let density = Self.allCases.first(where: { $0.byteCount == byteCount }) else { return nil }
        self = density
    }

    var sectors: Int { rawValue }
    var byteCount: Int { Self.cylinders * 2 * sectors * Self.sectorBytes }
    /// NeXT's code for a disk of 1, 2 or 4 MB unformatted.
    var mediaCode: UInt8 { self == .double ? 3 : self == .high ? 2 : 1 }
    /// The one data rate its tracks can be read at.
    var rate: DataRate { self == .double ? .kbit250 : self == .high ? .kbit500 : .kbit1000 }
}

/// The data rates, by the two bits that select them in DSR and CCR.
enum DataRate: UInt8 {
    case kbit500, kbit300, kbit250, kbit1000

    init(bits: UInt8) { self = DataRate(rawValue: bits & 3)! }

    var kilobits: Int { [500, 300, 250, 1000][Int(rawValue)] }
    var isHigh: Bool { self == .kbit500 || self == .kbit1000 }
}

struct Diskette {
    let media: Media
    let density: Density

    init?(_ media: Media) {
        guard let density = Density(byteCount: media.byteCount) else { return nil }
        self.media = media
        self.density = density
    }

    /// Where a sector is in the image; nil if the track has none of that number.
    func offset(cylinder: Int, head: Int, sector: Int) -> Int? {
        guard (1...density.sectors).contains(sector) else { return nil }
        return ((cylinder * 2 + head) * density.sectors + sector - 1) * Density.sectorBytes
    }
}

/// The drive keeps its disk and the place of its head whatever happens to the controller.
struct Drive {
    /// Microseconds a disk takes to turn once: 300 turns a minute.
    static let turn: UInt64 = 200_000

    /// False for a board with no drive: nothing answers on the cable.
    let isFitted: Bool
    var disk: Diskette?
    private(set) var cylinder = 0

    init(isFitted: Bool) { self.isFitted = isFitted }

    var isAtTrack0: Bool { isFitted && cylinder == 0 }
    var isWriteProtected: Bool { disk.map { !$0.media.isWritable } ?? false }
    /// One sector passing the head; with no disk, the longest.
    var sectorTime: UInt64 { Self.turn / UInt64(disk?.density.sectors ?? Density.double.sectors) }

    func canRead(at rate: DataRate) -> Bool { cylinder < Density.cylinders && disk?.density.rate == rate }

    /// Answers the steps it took.
    mutating func seek(to target: Int) -> Int {
        defer { cylinder = target }
        return abs(target - cylinder)
    }
}
