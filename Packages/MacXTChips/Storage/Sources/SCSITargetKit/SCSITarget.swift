// Clean-room single-LUN SCSI target (disk image, writable disk, CD-ROM drive),
// written from CLEANROOM_SPEC.md only.

import EmulatorMedia
import Foundation

/// Sense data waiting for REQUEST SENSE.
private struct Sense {
    var key: UInt8 = 0
    var code: UInt8 = 0
    var lba: UInt32?
}

/// Big-endian field access over a byte collection.
private extension Collection where Element == UInt8, Index == Int {
    func uint(_ at: Int, _ width: Int) -> Int {
        (at..<at + width).reduce(0) { $0 << 8 | Int(self[startIndex + $1]) }
    }
    func int32(_ at: Int) -> Int { Int(Int32(truncatingIfNeeded: uint(at, 4))) }
}

private func bigEndian(_ value: Int, _ width: Int) -> [UInt8] {
    (0..<width).reversed().map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }

/// A rejected command: sense key, additional sense code, optional LBA.
private struct CheckCondition: Error {
    let key: UInt8
    let code: UInt8
    var lba: Int? = nil
    static func field() -> CheckCondition { CheckCondition(key: 5, code: 0x24) }
    static func notReady() -> CheckCondition { CheckCondition(key: 2, code: 0x04) }
    static func protected() -> CheckCondition { CheckCondition(key: 7, code: 0x27) }
}

public struct SCSITarget {
    public enum Medium { case disk, cdROM }
    public enum ImageError: Error { case invalidSize, cannotOpen(String) }

    public struct Reply {
        public var status: UInt8
        public let data: Data
        public var dataOut = 0
        public var message: UInt8 { 0 }
    }

    private static let maxBlocks = Int(UInt32.max)
    private static let superblockSize = 1376
    private static let ufsMagic = 0x0001_1954
    private static let clockSlack = 60 * 86_400

    public let medium: Medium
    public let blockSize: Int
    public let isRemovable: Bool
    public var clockTime: Int?
    public var transformRead: ((inout Data) -> Void)?

    private var media: Media?
    private var sense = Sense()
    private var writeLBA = 0
    /// nil = not yet looked up; .some(nil) = no usable superblock.
    private var superblock: Int??

    public var blockCount: Int { (media?.byteCount ?? 0) / blockSize }
    public var writable: Bool { medium == .disk && media?.isWritable == true }
    public var hasMedia: Bool { media != nil }

    private static func blockSize(_ medium: Medium) -> Int { medium == .cdROM ? 2048 : 512 }

    private static func checkWhole(_ bytes: Int, _ size: Int) throws {
        guard bytes > 0, bytes % size == 0, bytes / size <= maxBlocks else { throw ImageError.invalidSize }
    }

    private init(medium: Medium, removable: Bool, media: Media?) {
        self.medium = medium
        blockSize = Self.blockSize(medium)
        isRemovable = removable
        self.media = media
    }

    public init(url: URL, medium: Medium) throws {
        try self.init(image: Data(contentsOf: url, options: .mappedIfSafe), medium: medium)
    }

    public init(image: Data, medium: Medium) throws {
        try Self.checkWhole(image.count, Self.blockSize(medium))
        self.init(medium: medium, removable: false, media: Media(data: Data(image)))
    }

    public init(writableDisk url: URL, backend: Media.Backend = .standard) throws {
        guard let disk = try? Media(url: url, writable: true, backend: backend), disk.isWritable else {
            throw ImageError.cannotOpen(url.path)
        }
        try Self.checkWhole(disk.byteCount, 512)
        self.init(medium: .disk, removable: false, media: disk)
    }

    public init(cdROMDrive media: Media?) throws {
        self.init(medium: .cdROM, removable: true, media: nil)
        if let media { try insert(media) }
    }

    public mutating func insert(_ media: Media) throws {
        guard isRemovable else { return }
        guard media.byteCount >= blockSize, media.byteCount / blockSize <= Self.maxBlocks else {
            throw ImageError.invalidSize
        }
        self.media = media
        superblock = nil
        sense = Sense()
    }

    public mutating func eject() {
        guard isRemovable else { return }
        media = nil
        superblock = nil
    }

    public mutating func reset() { sense = Sense() }

    public mutating func write(_ block: [UInt8]) -> Bool {
        guard writable, let media, media.write(block, at: writeLBA * blockSize) else {
            sense = Sense(key: 3, code: 0x03, lba: UInt32(truncatingIfNeeded: writeLBA))
            return false
        }
        if writeLBA == 0 { superblock = nil }
        writeLBA += 1
        return true
    }

    // MARK: Commands

    public mutating func execute(_ cdb: [UInt8]) -> Reply {
        do {
            return try run(cdb)
        } catch let check as CheckCondition {
            sense = Sense(key: check.key, code: check.code, lba: check.lba.map { UInt32(truncatingIfNeeded: $0) })
            return Reply(status: 2, data: Data())
        } catch {
            preconditionFailure("unexpected \(error)")
        }
    }

    private static func commandLength(_ opcode: UInt8) -> Int? {
        switch opcode {
        case 0x00, 0x03, 0x04, 0x08, 0x0A, 0x12, 0x1A, 0x1B: return 6
        case 0x25, 0x28, 0x2A: return 10
        default: return nil
        }
    }

    private mutating func run(_ cdb: [UInt8]) throws -> Reply {
        guard let opcode = cdb.first else { throw CheckCondition.field() }
        guard let length = Self.commandLength(opcode) else { throw CheckCondition(key: 5, code: 0x20) }
        guard cdb.count == length, cdb[length - 1] == 0 else { throw CheckCondition.field() }
        let lun = cdb[1] >> 5
        if lun != 0 && opcode != 0x12 && opcode != 0x03 { throw CheckCondition(key: 5, code: 0x25) }

        func require(_ ok: Bool) throws { if !ok { throw CheckCondition.field() } }
        func ok(_ bytes: [UInt8] = []) -> Reply { Reply(status: 0, data: Data(bytes)) }

        switch opcode {
        case 0x00:
            try require(cdb[1...4].allSatisfy { $0 == 0 })
            guard hasMedia else { throw CheckCondition.notReady() }
            return ok()

        case 0x12:
            try require(cdb[1] & 0x1F == 0 && cdb[2] == 0 && cdb[3] == 0)
            return ok(Array(inquiry(lun: lun).prefix(Int(cdb[4]))))

        case 0x03:
            try require(cdb[1] & 0x1F == 0 && cdb[2] == 0 && cdb[3] == 0)
            var out = [UInt8](repeating: 0, count: 18)
            out[0] = sense.lba == nil ? 0x70 : 0xF0
            out[2] = sense.key
            if let lba = sense.lba { out.replaceSubrange(3...6, with: bigEndian(Int(lba), 4)) }
            out[7] = 10
            out[12] = sense.code
            reset()
            return ok(Array(out.prefix(cdb[4] == 0 ? 4 : Int(cdb[4]))))

        case 0x25:
            try require(cdb[1...8].allSatisfy { $0 == 0 })
            guard hasMedia else { throw CheckCondition.notReady() }
            return ok(bigEndian(blockCount - 1, 4) + bigEndian(blockSize, 4))

        case 0x04:
            try require(cdb[1] & 0x1F == 0)
            guard writable else { throw CheckCondition.protected() }
            return ok()

        case 0x1B:
            let allowed: UInt8 = isRemovable ? 0xFC : 0xFE
            try require(cdb[1] & 0x1E == 0 && cdb[2] == 0 && cdb[3] == 0 && cdb[4] & allowed == 0)
            if cdb[4] & 0x03 == 0x02 { eject() }
            return ok()

        case 0x1A:
            return ok(try modeSense(cdb))

        default:
            return try transfer(cdb, opcode: opcode)
        }
    }

    private func inquiry(lun: UInt8) -> [UInt8] {
        let type: UInt8 = lun != 0 ? 0x7F : (medium == .cdROM ? 5 : 0)
        // The devices are this emulator's own and say so; none is a model of a marketed drive.
        let product = isRemovable ? "CD-ROM DRIVE    " : writable ? "HARD DISK       " : "READ ONLY IMAGE "
        return [type, medium == .cdROM ? 0x80 : 0, 1, 1, 31, 0, 0, 0]
            + ascii("MacXT   ")
            + ascii(product)
            + ascii("0001")
    }

    private func modeSense(_ cdb: [UInt8]) throws -> [UInt8] {
        guard cdb[1] & 0x17 == 0, cdb[3] == 0 else { throw CheckCondition.field() }
        switch cdb[2] >> 6 {
        case 1: throw CheckCondition.field()
        case 3: throw CheckCondition(key: 5, code: 0x39)
        default: break
        }
        guard hasMedia else { throw CheckCondition.notReady() }
        let withDescriptor = cdb[1] & 0x08 == 0
        let code = cdb[2] & 0x3F
        let pageBytes: Int
        switch code {
        case 0, 1: pageBytes = 4
        case 3: pageBytes = 24
        case 4: pageBytes = 20
        case 0x3F: pageBytes = 52
        default: throw CheckCondition.field()
        }
        let headerBytes = withDescriptor ? 12 : 4
        var out = [UInt8](repeating: 0, count: headerBytes + pageBytes)
        out[0] = UInt8(out.count - 1)
        out[2] = writable ? 0 : 0x80
        out[3] = withDescriptor ? 8 : 0
        func put(_ value: Int, at: Int, width: Int) {
            for byte in 0..<width {
                out[at + byte] = UInt8(truncatingIfNeeded: value >> ((width - byte - 1) * 8))
            }
        }
        if withDescriptor {
            put(min(blockCount, 0xFF_FFFF), at: 5, width: 3)
            put(blockSize, at: 9, width: 3)
        }
        var at = headerBytes
        func page(_ number: UInt8) {
            out[at] = number
            switch number {
            case 0, 1:
                out[at + 1] = 2
                if number == 0 { out[at + 2] = 0x80 } else { out[at + 3] = 0x1B }
                at += 4
            case 3:
                out[at + 1] = 0x16
                put(32, at: at + 10, width: 2)
                put(blockSize, at: at + 12, width: 2)
                out[at + 15] = 1
                out[at + 20] = medium == .disk ? 0x80 : 0xA0
                at += 24
            default:
                out[at + 1] = 0x12
                put((blockCount + 127) / 128, at: at + 2, width: 3)
                out[at + 5] = 4
                at += 20
            }
        }
        if code == 0x3F {
            page(1); page(3); page(4); page(0)
        } else {
            page(code)
        }
        return Array(out.prefix(Int(cdb[4])))
    }

    private mutating func transfer(_ cdb: [UInt8], opcode: UInt8) throws -> Reply {
        let isWrite = opcode & 0x0F == 0x0A
        guard let media else { throw CheckCondition.notReady() }
        if isWrite && !writable { throw CheckCondition.protected() }

        let lba: Int, count: Int
        if opcode < 0x20 {
            lba = Int(cdb[1] & 0x1F) << 16 | cdb.uint(2, 2)
            count = cdb[4] == 0 ? 256 : Int(cdb[4])
        } else {
            guard cdb[1] & 0x1F == 0, cdb[6] == 0 else { throw CheckCondition.field() }
            lba = cdb.uint(2, 4)
            count = cdb.uint(7, 2)
        }
        if count == 0 { return Reply(status: 0, data: Data()) }
        guard lba + count <= blockCount else {
            throw CheckCondition(key: 5, code: 0x21, lba: lba >= blockCount ? lba : blockCount)
        }
        if isWrite {
            writeLBA = lba
            return Reply(status: 0, data: Data(), dataOut: count * blockSize)
        }
        let range = lba * blockSize..<(lba + count) * blockSize
        guard var data = media.read(range) else { throw CheckCondition(key: 3, code: 0x11, lba: lba) }
        transformRead?(&data)
        if let clock = clockTime { adjustClock(&data, range: range, clock: clock, media: media) }
        return Reply(status: 0, data: data)
    }

    // MARK: Root file system clock adjustment

    /// Byte offset of the root UFS superblock described by the NeXT disk label, if any.
    private static func findSuperblock(_ media: Media) -> Int? {
        guard media.byteCount >= 512,
              let label = media.read(0..<min(media.byteCount, 1024)).map(Array.init) else { return nil }
        guard ["NeXT", "dlV2", "dlV3"].map(ascii).contains(Array(label[0..<4])) else { return nil }
        let sectorSize = label.int32(92)
        guard [512, 1024, 2048, 4096].contains(sectorSize) else { return nil }
        let frontPorch = label.uint(112, 2)
        let partition = Int(label[188]) - Int(UInt8(ascii: "a"))
        guard (0...7).contains(partition) else { return nil }
        let entry = 190 + partition * 46
        guard entry + 4 <= label.count else { return nil }
        let base = label.int32(entry)
        guard base >= 0 else { return nil }
        let start = (frontPorch + base) * sectorSize + 8192
        return start + superblockSize <= media.byteCount ? start : nil
    }

    private mutating func adjustClock(_ data: inout Data, range: Range<Int>, clock: Int, media: Media) {
        if superblock == nil { superblock = .some(Self.findSuperblock(media)) }
        guard let found = superblock, let start = found,
              range.lowerBound <= start, start + Self.superblockSize <= range.upperBound else { return }
        let local = start - range.lowerBound
        let bytes = [UInt8](data[(data.startIndex + local)..<(data.startIndex + local + Self.superblockSize)])
        guard bytes.uint(1372, 4) == Self.ufsMagic else { return }
        let stamp = bytes.int32(32)
        guard abs(stamp - clock) > Self.clockSlack else { return }
        let at = data.startIndex + local + 32
        data.replaceSubrange(at..<at + 4, with: bigEndian(clock - 60, 4))
    }
}
