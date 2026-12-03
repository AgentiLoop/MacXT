import Foundation

/// Read-only, single-LUN SCSI image target. Command layouts/status/sense reference:
/// Previous src/scsi.c (SCSI_GetOffset/GetCount, Inquiry, ReadCapacity, RequestSense).
/// This is a command layer, not an ESP bus-phase or DMA implementation.
struct SCSITarget {
    enum Medium { case disk, cdROM }
    enum ImageError: Error { case invalidSize }
    struct Reply {
        let status: UInt8
        let data: Data
        // Every supported command completes with COMMAND COMPLETE.
        var message: UInt8 { 0 }
    }

    private let image: Data
    let medium: Medium
    let blockSize: Int
    var blockCount: Int { image.count / blockSize }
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
        self.medium = medium
        blockSize = size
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
    /// by the transport too. No linked commands, VPD pages, writes or eject yet.
    mutating func execute(_ cdb: [UInt8]) -> Reply {
        guard let opcode = cdb.first else { return fail(5, 0x24) }
        let length: Int
        switch opcode {
        case 0x00, 0x03, 0x08, 0x0A, 0x12: length = 6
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
            data.replaceSubrange(16..<32, with: Array("READ ONLY IMAGE ".utf8))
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
        case 0x0A, 0x2A: return fail(7, 0x27) // DATA PROTECT / write protected
        default: // READ(6) or READ(10)
            let lba: UInt32
            let count: Int
            if opcode == 0x08 {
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
            let start = Int(lba) * blockSize
            return Reply(status: 0, data: image.subdata(in: start..<(start + count * blockSize)))
        }
    }
}
