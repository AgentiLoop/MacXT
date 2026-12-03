import Foundation

/// Single-LUN SCSI image target: a read-only image, or a writable hard disk whose image
/// file is read and written in place. Command layouts/status/sense reference: Previous
/// src/scsi.c (SCSI_GetOffset/GetCount, Inquiry, ReadCapacity, RequestSense, ModeSense,
/// WriteSector, StartStop, FormatDrive); emulator evidence, not a drive's documentation.
/// This is a command layer, not an ESP bus-phase or DMA implementation.
struct SCSITarget {
    enum Medium { case disk, cdROM }
    enum ImageError: Error { case invalidSize, cannotOpen(String) }
    struct Reply {
        var status: UInt8
        let data: Data
        /// Bytes the target expects in a DATA OUT phase: the whole blocks of a WRITE.
        var dataOut = 0
        // Every supported command completes with COMMAND COMPLETE.
        var message: UInt8 { 0 }
    }

    /// An image file open for reading and writing, closed with the last copy of its target.
    private final class File {
        let descriptor: Int32
        init?(path: String) {
            descriptor = open(path, O_RDWR)
            if descriptor < 0 { return nil }
        }
        deinit { close(descriptor) }
    }

    private let image: Data // empty for a writable disk
    private let file: File?
    private let byteCount: Int
    let medium: Medium
    let blockSize: Int
    var blockCount: Int { byteCount / blockSize }
    var writable: Bool { file != nil }
    private var writeLBA: UInt32 = 0
    private var senseKey: UInt8 = 0
    private var senseCode: UInt8 = 0
    private var senseLBA: UInt32?

    init(url: URL, medium: Medium) throws {
        try self.init(image: Data(contentsOf: url, options: .mappedIfSafe), medium: medium)
    }

    init(image: Data, medium: Medium) throws {
        let size = medium == .cdROM ? 2048 : 512
        guard !image.isEmpty, image.count % size == 0,
              UInt64(image.count / size) <= UInt64(UInt32.max) else { throw ImageError.invalidSize }
        self.image = Data(image) // normalize indices even if caller passed a Data slice
        file = nil
        byteCount = image.count
        self.medium = medium
        blockSize = size
    }

    /// A hard disk with 512-byte blocks backed by the existing file at `url`. Guest writes
    /// go straight to that file, so it must never be one of the user's original media.
    init(writableDisk url: URL) throws {
        guard let file = File(path: url.path) else { throw ImageError.cannotOpen(url.path) }
        let size = Int(lseek(file.descriptor, 0, SEEK_END))
        guard size > 0, size % 512 == 0, UInt64(size / 512) <= UInt64(UInt32.max) else { throw ImageError.invalidSize }
        image = Data()
        self.file = file
        byteCount = size
        medium = .disk
        blockSize = 512
    }

    private func stored(_ range: Range<Int>) -> Data? {
        guard let file else { return image.subdata(in: range) }
        var data = Data(count: range.count)
        let count = data.withUnsafeMutableBytes { pread(file.descriptor, $0.baseAddress, range.count, off_t(range.lowerBound)) }
        return count == range.count ? data : nil
    }

    /// The host's time in seconds since 1970, for a guest whose clock chip shows it.
    ///
    /// NeXTSTEP 3.3 believes the clock chip at startup only while it is within 90 days of
    /// the time its root file system was last written (`fs_time` in the superblock). Past
    /// that it prints "preposterous time in Real Time Clock", takes the file system's
    /// time and sets the chip to it (kernel mk-171.9, `inittodr` at $040651FC), so a disk
    /// last written in 1994 holds the clock in 1994. With this set, a read of the root
    /// superblock returns a minute before it in that field while the stored value is more
    /// than 60 days away. The image is not changed: the guest stores the field itself the
    /// next time it writes the superblock.
    var clockTime: Int?
    // Where the root file system's superblock starts, according to the disk label; looked
    // up on the first read and again after the guest writes the label.
    private var rootSuperblock: Int??
    private static let superblockTime = 32, superblockMagic = 1372

    /// NeXT disk label in block 0 ("NeXT", "dlV2" or "dlV3"): sector size at 92, front porch
    /// in sectors at 112, root partition letter at 188 and the partitions, 46 bytes each
    /// with their base in sectors first, from 190. The superblock is 8192 bytes into the
    /// partition (NeXTSTEP <nextdev/disk.h>, 4.3BSD <ufs/fs.h>).
    private func labelledRootSuperblock() -> Int? {
        guard byteCount >= 512, let label = stored(0..<512),
              [Data("NeXT".utf8), Data("dlV2".utf8), Data("dlV3".utf8)].contains(label[0..<4]) else { return nil }
        func long(_ offset: Int) -> Int { Int(Int32(bitPattern: label[offset..<offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) })) }
        let sectorSize = long(92), front = Int(label[112]) << 8 | Int(label[113])
        let partition = Int(label[188]) - 0x61
        guard [512, 1024, 2048, 4096].contains(sectorSize), (0..<8).contains(partition) else { return nil }
        let base = long(190 + partition * 46)
        guard base >= 0 else { return nil }
        let start = (front + base) * sectorSize + 8192
        return start + Self.superblockMagic + 4 <= byteCount ? start : nil
    }

    private mutating func read(_ range: Range<Int>) -> Data? {
        guard var data = stored(range) else { return nil }
        guard let clockTime else { return data }
        if rootSuperblock == nil { rootSuperblock = .some(labelledRootSuperblock()) }
        guard let start = rootSuperblock ?? nil, range.lowerBound <= start,
              start + Self.superblockMagic + 4 <= range.upperBound else { return data }
        let block = start - range.lowerBound
        func long(_ offset: Int) -> UInt32 { data[block + offset..<block + offset + 4].reduce(UInt32(0)) { $0 << 8 | UInt32($1) } }
        guard long(Self.superblockMagic) == 0x0001_1954 else { return data }
        if abs(Int(Int32(bitPattern: long(Self.superblockTime))) - clockTime) > 60 * 86_400 {
            let time = UInt32(truncatingIfNeeded: clockTime - 60)
            data.replaceSubrange(block + Self.superblockTime..<block + Self.superblockTime + 4,
                                 with: [UInt8(time >> 24), UInt8(truncatingIfNeeded: time >> 16), UInt8(truncatingIfNeeded: time >> 8), UInt8(truncatingIfNeeded: time)])
        }
        return data
    }

    /// Stores the next block of the WRITE in progress (Previous scsi_write_sector).
    /// False, with MEDIUM ERROR sense, when the host file cannot be written.
    mutating func write(_ block: [UInt8]) -> Bool {
        guard let file, pwrite(file.descriptor, block, block.count, off_t(writeLBA) * off_t(blockSize)) == block.count else {
            senseKey = 3
            senseCode = 0x03
            senseLBA = writeLBA
            return false
        }
        if writeLBA == 0 { rootSuperblock = nil } // a new label
        writeLBA += 1
        return true
    }

    /// Previous SCSI_GetModePage: the pages it answers, with its guessed geometry of
    /// 4 heads and 32 sectors per track.
    private func modePage(_ code: UInt8) -> [UInt8]? {
        let sectors = 32, heads = 4
        var cylinders = blockCount / (heads * sectors)
        if cylinders == 0 || blockCount % (heads * sectors) != 0 { cylinders += 1 }
        switch code {
        case 0x00: return [0x00, 0x02, 0x80, 0x00]
        case 0x01: return [0x01, 0x02, 0x00, 0x1B] // error recovery: retry count
        case 0x03: // format device: sectors per track, bytes per sector, interleave 1
            return [0x03, 0x16, 0, 0, 0, 0, 0, 0, 0, 0, UInt8(sectors >> 8), UInt8(sectors & 0xFF),
                    UInt8(blockSize >> 8), UInt8(blockSize & 0xFF), 0, 1, 0, 0, 0, 0,
                    medium == .disk ? 0x80 : 0xA0, 0, 0, 0]
        case 0x04: // rigid disk geometry: cylinders and heads
            return [0x04, 0x12] + Self.bytes(UInt32(cylinders))[1...] + [UInt8(heads)] + [UInt8](repeating: 0, count: 14)
        default: return nil
        }
    }

    /// Bus reset clears contingent sense, but never detaches or changes the image.
    mutating func reset() {
        senseKey = 0
        senseCode = 0
        senseLBA = nil
    }

    private static func bytes(_ value: UInt32) -> [UInt8] {
        [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
    }

    private mutating func fail(_ key: UInt8 = 5, _ code: UInt8, lba: UInt32? = nil) -> Reply {
        senseKey = key
        senseCode = code
        senseLBA = lba
        return Reply(status: 2, data: Data())
    }

    /// Exact six/ten-byte CDBs only. Unsupported operations fail rather than silently
    /// succeeding. LUN is encoded in byte 1; an ESP IDENTIFY message must be checked
    /// by the transport too. No linked commands, VPD pages, MODE SELECT or eject yet.
    mutating func execute(_ cdb: [UInt8]) -> Reply {
        guard let opcode = cdb.first else { return fail(5, 0x24) }
        let length: Int
        switch opcode {
        case 0x00, 0x03, 0x04, 0x08, 0x0A, 0x12, 0x1A, 0x1B: length = 6
        case 0x25, 0x28, 0x2A: length = 10
        default: return fail(5, 0x20)
        }
        guard cdb.count == length, cdb[length - 1] == 0 else { return fail(5, 0x24) }
        let lun = cdb[1] >> 5
        if lun != 0 && opcode != 0x12 && opcode != 0x03 { return fail(5, 0x25) }
        switch opcode {
        case 0x00: // TEST UNIT READY: an attached, validated image is ready.
            guard cdb[1...4].allSatisfy({ $0 == 0 }) else { return fail(5, 0x24) }
            return Reply(status: 0, data: Data())
        case 0x12: // INQUIRY, standard page only, no unsupported feature claims.
            guard cdb[1] & 0x1F == 0, cdb[2] == 0, cdb[3] == 0 else { return fail(5, 0x24) }
            var data = [UInt8](repeating: 0, count: 36)
            data[0] = lun == 0 ? (medium == .cdROM ? 5 : 0) : 0x7F
            data[1] = medium == .cdROM ? 0x80 : 0
            data[2] = 1
            data[3] = 1
            data[4] = 31
            data.replaceSubrange(8..<16, with: Array("MacXT   ".utf8))
            data.replaceSubrange(16..<32, with: Array((writable ? "HARD DISK       " : "READ ONLY IMAGE ").utf8))
            data.replaceSubrange(32..<36, with: Array("0001".utf8))
            return Reply(status: 0, data: Data(data.prefix(Int(cdb[4]))))
        case 0x03: // Fixed-format REQUEST SENSE; SCSI-1 zero allocation requests four bytes.
            guard cdb[1] & 0x1F == 0, cdb[2] == 0, cdb[3] == 0 else { return fail(5, 0x24) }
            var data = [UInt8](repeating: 0, count: 18)
            data[0] = senseLBA == nil ? 0x70 : 0xF0
            data[2] = senseKey
            data[7] = 10
            data[12] = senseCode
            if let lba = senseLBA { data.replaceSubrange(3..<7, with: Self.bytes(lba)) }
            reset()
            return Reply(status: 0, data: Data(data.prefix(cdb[4] == 0 ? 4 : Int(cdb[4]))))
        case 0x25: // READ CAPACITY(10), PMI=0 only.
            guard cdb[1...8].allSatisfy({ $0 == 0 }) else { return fail(5, 0x24) }
            return Reply(status: 0, data: Data(Self.bytes(UInt32(blockCount - 1)) + Self.bytes(UInt32(blockSize))))
        case 0x04: // FORMAT UNIT without a defect list: nothing to do for an image.
            guard cdb[1] & 0x1F == 0 else { return fail(5, 0x24) }
            return writable ? Reply(status: 0, data: Data()) : fail(7, 0x27)
        case 0x1B: // START STOP UNIT (immediate or not). Eject is not modeled.
            guard cdb[1] & 0x1E == 0, cdb[2] == 0, cdb[3] == 0, cdb[4] & 0xFE == 0 else { return fail(5, 0x24) }
            return Reply(status: 0, data: Data())
        case 0x1A: // MODE SENSE(6): header, block descriptor, then current or default pages.
            guard cdb[1] & 0x17 == 0, cdb[3] == 0 else { return fail(5, 0x24) }
            if cdb[2] >> 6 == 1 { return fail(5, 0x24) } // changeable values
            if cdb[2] >> 6 == 3 { return fail(5, 0x39) } // saved values
            let descriptor = cdb[1] & 0x08 == 0
            var data: [UInt8] = [0, 0, writable ? 0 : 0x80, descriptor ? 8 : 0]
            if descriptor {
                data += [0] + Self.bytes(UInt32(truncatingIfNeeded: min(blockCount, 0xFF_FFFF)))[1...]
                data += [0] + Self.bytes(UInt32(blockSize))[1...]
            }
            for code in cdb[2] & 0x3F == 0x3F ? [1, 3, 4, 0] : [cdb[2] & 0x3F] {
                guard let page = modePage(code) else { return fail(5, 0x24) }
                data += page
            }
            data[0] = UInt8(data.count - 1)
            return Reply(status: 0, data: Data(data.prefix(Int(cdb[4]))))
        default: // READ(6)/READ(10) and WRITE(6)/WRITE(10)
            let write = opcode & 0x0F == 0x0A
            if write && !writable { return fail(7, 0x27) } // DATA PROTECT / write protected
            let lba: UInt32
            let count: Int
            if opcode < 0x20 {
                lba = UInt32(cdb[1] & 0x1F) << 16 | UInt32(cdb[2]) << 8 | UInt32(cdb[3])
                count = cdb[4] == 0 ? 256 : Int(cdb[4])
            } else {
                guard cdb[1] & 0x1F == 0, cdb[6] == 0 else { return fail(5, 0x24) }
                lba = cdb[2...5].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                count = Int(cdb[7]) * 256 + Int(cdb[8])
            }
            if count == 0 { return Reply(status: 0, data: Data()) }
            guard UInt64(lba) + UInt64(count) <= UInt64(blockCount) else {
                return fail(5, 0x21, lba: lba >= UInt32(blockCount) ? lba : UInt32(blockCount))
            }
            if write {
                writeLBA = lba
                return Reply(status: 0, data: Data(), dataOut: count * blockSize)
            }
            let start = Int(lba) * blockSize
            guard let data = read(start..<(start + count * blockSize)) else { return fail(3, 0x11, lba: lba) }
            return Reply(status: 0, data: data)
        }
    }
}
