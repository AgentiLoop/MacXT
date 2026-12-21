// Manual: ANSI X3.131-1994 (SCSI-2) command set: TEST UNIT READY (00h), REQUEST SENSE (03h), FORMAT
//   UNIT (04h), READ(6) (08h), WRITE(6) (0Ah), INQUIRY (12h), MODE SENSE(6) (1Ah), START STOP UNIT
//   (1Bh), READ CAPACITY (25h), READ(10) (28h) and WRITE(10) (2Ah).
//   MODE SENSE and its pages: 8.2.10, 8.3.3, 9.3.3 and 14.3.3 of the standard, read in the text
//   kept at Johannes Gutenberg University Mainz (SCSI2-08, -09, -14); the geometry the pages
//   report is what NeXT's driver assumes for a disk that reports none.
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md; MODE SENSE in CLEANROOM_SPEC.md, with the evidence in Part 6.

import EmulatorMedia
import Foundation

public struct SCSITarget {
    public enum Medium { case disk, cdROM }
    public enum ImageError: Error { case invalidSize, cannotOpen(String) }
    public struct Reply {
        public var status: UInt8
        public let data: Data
        public var dataOut = 0
        public var message: UInt8 { 0 }
    }
    public let medium: Medium
    public let blockSize: Int
    public let isRemovable: Bool
    public var clockTime: Int?
    public var transformRead: ((inout Data) -> Void)?
    private var media: Media?
    private var senseKey: UInt8 = 0
    private var senseCode: UInt8 = 0
    private var senseAddress: UInt32?
    private var unitAttentionPending = false
    private var writePosition = 0
    private var searchedSuperblock = false
    private var superblock: Int?
    public var blockCount: Int { (media?.byteCount ?? 0) / blockSize }
    public var writable: Bool { medium == .disk && (media?.isWritable ?? false) }
    public var hasMedia: Bool { media != nil }
    /// The medium in the drive, for watching its activity.
    public var currentMedia: Media? { media }

    /// A read-only image read in place: nothing is loaded into memory, whatever its size.
    public init(url: URL, medium: Medium) throws {
        self.medium = medium
        blockSize = medium == .disk ? 512 : 2048
        isRemovable = false
        let opened = try Media(url: url)
        guard opened.byteCount % blockSize == 0, opened.byteCount / blockSize <= Int(UInt32.max) else { throw ImageError.invalidSize }
        media = opened
    }
    public init(image: Data, medium: Medium) throws {
        self.medium = medium
        blockSize = medium == .disk ? 512 : 2048
        isRemovable = false
        guard image.count > 0, image.count % blockSize == 0, image.count / blockSize <= Int(UInt32.max) else { throw ImageError.invalidSize }
        media = Media(data: Data(Array(image)))
    }
    public init(writableDisk url: URL) throws {
        medium = .disk
        blockSize = 512
        isRemovable = false
        guard let opened = try? Media(url: url, writable: true), opened.isWritable else { throw ImageError.cannotOpen(url.path) }
        guard opened.byteCount > 0, opened.byteCount % 512 == 0, opened.byteCount / 512 <= Int(UInt32.max) else { throw ImageError.invalidSize }
        media = opened
    }
    public init(cdROMDrive media: Media?) throws {
        medium = .cdROM
        blockSize = 2048
        isRemovable = true
        if let media { try insert(media) }
    }
    public mutating func insert(_ media: Media) throws {
        guard isRemovable else { return }
        guard media.byteCount >= blockSize, media.byteCount / blockSize <= Int(UInt32.max) else { throw ImageError.invalidSize }
        // A CD whose Apple partition map counts sectors, not blocks, is shown with a map in blocks (AppleCDLayout).
        self.media = medium == .cdROM ? media.blockAlignedAppleMap() ?? media : media
        clearSense()
        searchedSuperblock = false
        superblock = nil
    }
    public mutating func eject() {
        guard isRemovable else { return }
        media = nil
        searchedSuperblock = false
        superblock = nil
    }
    public mutating func reset() {
        clearSense()
        unitAttentionPending = true
    }
    private mutating func clearSense() { senseKey = 0; senseCode = 0; senseAddress = nil }
    private mutating func failure(_ code: UInt8, key: UInt8 = 5, address: Int? = nil) -> Reply {
        senseKey = key
        senseCode = code
        senseAddress = address.map { UInt32(truncatingIfNeeded: $0) }
        return Reply(status: 2, data: Data())
    }
    /// One or more whole blocks of a WRITE's data, at the next position, in one host write.
    public mutating func write(_ wholeBlocks: [UInt8]) -> Bool {
        guard writable, media!.write(wholeBlocks, at: writePosition * blockSize) else {
            _ = failure(3, key: 3, address: writePosition)
            return false
        }
        if writePosition == 0 { searchedSuperblock = false; superblock = nil }
        writePosition += wholeBlocks.count / blockSize
        return true
    }
    private static func bytes(_ value: Int, count: Int) -> [UInt8] {
        (0..<count).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
    }
    private static func number(_ bytes: Data, _ offset: Int, _ count: Int = 4) -> Int {
        (offset..<(offset + count)).reduce(0) { ($0 << 8) | Int(bytes[$1]) }
    }
    private mutating func adjustClock(_ data: inout Data, offset: Int) {
        guard let clockTime, let media else { return }
        if !searchedSuperblock {
            searchedSuperblock = true
            if media.byteCount >= 512, let label = media.read(0..<min(1024, media.byteCount)),
               [Array("NeXT".utf8), Array("dlV2".utf8), Array("dlV3".utf8)].contains(Array(label.prefix(4))) {
                let sectorBytes = Int(Int32(bitPattern: UInt32(Self.number(label, 92))))
                let partition = Int(label[188]) - 97
                if [512, 1024, 2048, 4096].contains(sectorBytes), (0...7).contains(partition) {
                    let entry = 190 + 46 * partition
                    if entry + 4 <= label.count {
                        let base = Int(Int32(bitPattern: UInt32(Self.number(label, entry))))
                        let start = (Self.number(label, 112, 2) + base) * sectorBytes + 8192
                        if base >= 0 && start <= media.byteCount - 1376 { superblock = start }
                    }
                }
            }
        }
        guard let superblock, superblock >= offset, superblock + 1376 <= offset + data.count else { return }
        let start = superblock - offset
        guard Self.number(data, start + 1372) == 0x11954 else { return }
        let stored = Int(Int32(bitPattern: UInt32(Self.number(data, start + 32))))
        if abs(stored - clockTime) > 5_184_000 {
            data.replaceSubrange((start + 32)..<(start + 36), with: Self.bytes(clockTime - 60, count: 4))
        }
    }

    // MARK: MODE SENSE(6)

    /// What NeXT's disk driver takes a track and a cylinder to be when a disk does not say
    /// (measured, CLEANROOM_SPEC.md Part 6): 32 sectors of 1024 bytes a track, 4 tracks a
    /// cylinder, 3600 turns a minute. An image has no tracks: it reports these.
    private static let trackBytes = 32 * 1024
    private static let heads = 4
    private static let turnsAMinute = 3600

    /// The mode pages a medium has: a disk the format device page and the rigid disk
    /// geometry page (SCSI-2 9.3.3.3, 9.3.3.7); a CD-ROM none of clause 14's.
    private var modePages: [UInt8] { medium == .disk ? [3, 4] : [] }

    /// SCSI-2 8.2.10 and 8.3.3: the header, a block descriptor unless the command disables
    /// it, and the pages asked for; no more of it than the allocation length.
    private mutating func modeSense(_ cdb: [UInt8]) -> Reply {
        guard cdb[1] & 0x17 == 0 && cdb[3] == 0 else { return failure(0x24) }
        let control = cdb[2] >> 6, code = cdb[2] & 0x3F
        // Saved values (8.2.10.4): there are none.
        if control == 3 { return failure(0x39) }
        let pages: [UInt8]
        switch code {
        case 0: pages = []                    // the header and block descriptor alone (note 77)
        case 0x3F: pages = modePages
        default:
            guard modePages.contains(code) else { return failure(0x24) }
            pages = [code]
        }
        // Device-specific parameter: a disk's WP bit (table 154); a CD-ROM has none (table 265).
        let writeProtected = medium == .disk && !writable
        let describes = cdb[1] & 8 == 0
        var answer: [UInt8] = [0, 0, writeProtected ? 0x80 : 0, describes ? 8 : 0]
        if describes {
            // A count that does not fit the field's 24 bits is 0: all the unit's blocks.
            answer += [0] + Self.bytes(blockCount < 1 << 24 ? blockCount : 0, count: 3) + [0] + Self.bytes(blockSize, count: 3)
        }
        for page in pages {
            // Changeable values (8.2.10.2) are a mask, and nothing here can be changed.
            let values = page == 3 ? formatPage : geometryPage
            answer += control == 1 ? Array(values.prefix(2)) + [UInt8](repeating: 0, count: values.count - 2) : values
        }
        answer[0] = UInt8(answer.count - 1)
        return Reply(status: 0, data: Data(answer.prefix(Int(cdb[4]))))
    }

    /// Format device page (9.3.3.3): one zone, no alternates, soft sectors in ascending order.
    private var formatPage: [UInt8] {
        var page = [UInt8](repeating: 0, count: 24)
        page[0] = 3; page[1] = 22
        page.replaceSubrange(10..<12, with: Self.bytes(Self.trackBytes / blockSize, count: 2))
        page.replaceSubrange(12..<14, with: Self.bytes(blockSize, count: 2))
        page[15] = 1        // interleave: consecutive blocks follow one another
        page[20] = 0x80     // SSEC; table 164 leaves no "neither"
        return page
    }

    /// Rigid disk drive geometry page (9.3.3.7): every block lies on a cylinder; write
    /// precompensation and reduced write current start at the cylinder count, which is off.
    private var geometryPage: [UInt8] {
        let cylinderBlocks = Self.trackBytes / blockSize * Self.heads
        let cylinders = Self.bytes(min((blockCount + cylinderBlocks - 1) / cylinderBlocks, 0xFF_FFFF), count: 3)
        var page = [UInt8](repeating: 0, count: 24)
        page[0] = 4; page[1] = 22
        page.replaceSubrange(2..<5, with: cylinders)
        page[5] = UInt8(Self.heads)
        page.replaceSubrange(6..<9, with: cylinders)
        page.replaceSubrange(9..<12, with: cylinders)
        page.replaceSubrange(20..<22, with: Self.bytes(Self.turnsAMinute, count: 2))
        return page
    }

    public mutating func execute(_ cdb: [UInt8]) -> Reply {
        guard let opcode = cdb.first else { return failure(0x24) }
        let length: Int
        switch opcode {
        case 0, 3, 4, 8, 10, 0x12, 0x1A, 0x1B: length = 6
        case 0x25, 0x28, 0x2A: length = 10
        default: return failure(0x20)
        }
        guard cdb.count == length && cdb[length - 1] == 0 else { return failure(0x24) }
        let lun = cdb[1] >> 5
        guard lun == 0 || opcode == 3 || opcode == 0x12 else { return failure(0x25) }
        if unitAttentionPending && opcode != 3 && opcode != 0x12 {
            unitAttentionPending = false
            return failure(0x29, key: 6)
        }
        switch opcode {
        case 0:
            guard cdb[1...4].allSatisfy({ $0 == 0 }) else { return failure(0x24) }
            guard hasMedia else { return failure(4, key: 2) }
        case 3, 0x12:
            guard cdb[1] & 31 == 0 && cdb[2] == 0 && cdb[3] == 0 else { return failure(0x24) }
            var answer: [UInt8]
            var allocation = Int(cdb[4])
            if opcode == 3 {
                answer = [UInt8](repeating: 0, count: 18)
                answer[0] = lun != 0 || senseAddress == nil ? 0x70 : 0xF0
                answer[2] = lun != 0 ? 5 : senseKey
                if lun == 0, let senseAddress { answer.replaceSubrange(3..<7, with: Self.bytes(Int(senseAddress), count: 4)) }
                answer[7] = 10
                answer[12] = lun != 0 ? 0x25 : senseCode
                if allocation == 0 { allocation = 4 }
                if lun == 0 {
                    clearSense()
                    unitAttentionPending = false
                }
            } else {
                // ANSI version 2 and response data format 2: SCSI-2 (8.2.5), as the mode pages are.
                answer = [lun != 0 ? 0x7F : (medium == .cdROM ? 5 : 0), medium == .cdROM ? 0x80 : 0, 2, 2, 31, 0, 0, 0]
                answer += Array("MacXT   ".utf8)
                answer += Array((isRemovable ? "CD-ROM DRIVE    " : (writable ? "HARD DISK       " : "READ ONLY IMAGE ")).utf8)
                answer += Array("0001".utf8)
            }
            return Reply(status: 0, data: Data(answer.prefix(allocation)))
        case 0x25:
            guard cdb[1...8].allSatisfy({ $0 == 0 }) else { return failure(0x24) }
            guard hasMedia else { return failure(4, key: 2) }
            return Reply(status: 0, data: Data(Self.bytes(blockCount - 1, count: 4) + Self.bytes(blockSize, count: 4)))
        case 4:
            guard cdb[1] & 31 == 0 else { return failure(0x24) }
            guard writable else { return failure(0x27, key: 7) }
        case 0x1B:
            guard cdb[1] & 0x1E == 0 && cdb[2] == 0 && cdb[3] == 0 && cdb[4] & (isRemovable ? 0xFC : 0xFE) == 0 else { return failure(0x24) }
            if cdb[4] & 3 == 2 { eject() }
        case 0x1A: return modeSense(cdb)
        default:
            guard hasMedia else { return failure(4, key: 2) }
            let writing = opcode == 10 || opcode == 0x2A
            if writing && !writable { return failure(0x27, key: 7) }
            if length == 10 && (cdb[1] & 31 != 0 || cdb[6] != 0) { return failure(0x24) }
            let address: Int
            let count: Int
            if length == 6 {
                address = Int(cdb[1] & 31) * 65536 + Int(cdb[2]) * 256 + Int(cdb[3])
                count = cdb[4] == 0 ? 256 : Int(cdb[4])
            } else {
                address = cdb[2...5].reduce(0) { ($0 << 8) | Int($1) }
                count = Int(cdb[7]) * 256 + Int(cdb[8])
                if count == 0 { return Reply(status: 0, data: Data()) }
            }
            guard address + count <= blockCount else { return failure(0x21, address: address >= blockCount ? address : blockCount) }
            if writing {
                writePosition = address
                return Reply(status: 0, data: Data(), dataOut: count * blockSize)
            }
            let offset = address * blockSize
            guard var data = media!.read(offset..<(offset + count * blockSize)) else { return failure(0x11, key: 3, address: address) }
            transformRead?(&data)
            adjustClock(&data, offset: offset)
            return Reply(status: 0, data: data)
        }
        return Reply(status: 0, data: Data())
    }
}
