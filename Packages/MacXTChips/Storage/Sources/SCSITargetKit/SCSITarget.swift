// Manual: ANSI X3.131-1994 (SCSI-2) command set: TEST UNIT READY (00h), REQUEST SENSE (03h), FORMAT
//   UNIT (04h), READ(6) (08h), WRITE(6) (0Ah), INQUIRY (12h), MODE SENSE(6) (1Ah), START STOP UNIT
//   (1Bh), READ CAPACITY (25h), READ(10) (28h) and WRITE(10) (2Ah).
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md.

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
    public init(writableDisk url: URL, backend: Media.Backend = .standard) throws {
        medium = .disk
        blockSize = 512
        isRemovable = false
        guard let opened = try? Media(url: url, writable: true, backend: backend), opened.isWritable else { throw ImageError.cannotOpen(url.path) }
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
        self.media = media
        reset()
        searchedSuperblock = false
        superblock = nil
    }
    public mutating func eject() {
        guard isRemovable else { return }
        media = nil
        searchedSuperblock = false
        superblock = nil
    }
    public mutating func reset() { senseKey = 0; senseCode = 0; senseAddress = nil }
    private mutating func failure(_ code: UInt8, key: UInt8 = 5, address: Int? = nil) -> Reply {
        senseKey = key
        senseCode = code
        senseAddress = address.map { UInt32(truncatingIfNeeded: $0) }
        return Reply(status: 2, data: Data())
    }
    public mutating func write(_ block: [UInt8]) -> Bool {
        guard writable, media!.write(block, at: writePosition * blockSize) else {
            _ = failure(3, key: 3, address: writePosition)
            return false
        }
        if writePosition == 0 { searchedSuperblock = false; superblock = nil }
        writePosition += 1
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
                answer[0] = senseAddress == nil ? 0x70 : 0xF0
                answer[2] = senseKey
                if let senseAddress { answer.replaceSubrange(3..<7, with: Self.bytes(Int(senseAddress), count: 4)) }
                answer[7] = 10
                answer[12] = senseCode
                if allocation == 0 { allocation = 4 }
                reset()
            } else {
                answer = [lun != 0 ? 0x7F : (medium == .cdROM ? 5 : 0), medium == .cdROM ? 0x80 : 0, 1, 1, 31, 0, 0, 0]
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
        case 0x1A:
            guard cdb[1] & 0x17 == 0 && cdb[3] == 0 else { return failure(0x24) }
            if cdb[2] >> 6 == 1 { return failure(0x24) }
            if cdb[2] >> 6 == 3 { return failure(0x39) }
            guard hasMedia else { return failure(4, key: 2) }
            let page = cdb[2] & 63
            guard [0, 1, 3, 4, 63].contains(page) else { return failure(0x24) }
            let descriptor = cdb[1] & 8 == 0
            var answer: [UInt8] = [0, 0, writable ? 0 : 0x80, descriptor ? 8 : 0]
            if descriptor { answer += [0] + Self.bytes(min(blockCount, 0xFFFFFF), count: 3) + [0] + Self.bytes(blockSize, count: 3) }
            for item in page == 63 ? [UInt8(1), 3, 4, 0] : [page] {
                switch item {
                case 0: answer += [0, 2, 0x80, 0]
                case 1: answer += [1, 2, 0, 0x1B]
                case 3:
                    var bytes = [UInt8](repeating: 0, count: 24)
                    bytes[0] = 3; bytes[1] = 22; bytes[11] = 32
                    bytes.replaceSubrange(12..<14, with: Self.bytes(blockSize, count: 2))
                    bytes[15] = 1; bytes[20] = medium == .disk ? 0x80 : 0xA0
                    answer += bytes
                default:
                    var bytes = [UInt8](repeating: 0, count: 20)
                    bytes[0] = 4; bytes[1] = 18; bytes[5] = 4
                    bytes.replaceSubrange(2..<5, with: Self.bytes((blockCount + 127) / 128, count: 3))
                    answer += bytes
                }
            }
            answer[0] = UInt8(answer.count - 1)
            return Reply(status: 0, data: Data(answer.prefix(Int(cdb[4]))))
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
