// What MODE SENSE(6) tells of a medium. Manual: ANSI X3.131-1994 (SCSI-2), 8.2.10, 8.3.3, 9.3.3
// and 14.3.3. The geometry is what NeXT's driver assumes for a disk that reports none: an image
// has no tracks. CLEANROOM_SPEC.md, 3.5, with the evidence in Part 6.

struct ModeParameters {
    let blockSize: Int
    let blockCount: Int
    /// The two pages of a disk; a CD-ROM has none of clause 14's.
    let isDisk: Bool
    let isWritable: Bool

    // 32 sectors of 1024 bytes a track, 4 tracks a cylinder, 3600 turns a minute.
    private static let trackBytes = 32 * 1024
    private static let heads = 4
    private static let turnsAMinute = 3600

    /// The header, a block descriptor unless the command disables it, and the pages asked for.
    func answer(to command: CommandBlock) throws(Sense) -> [UInt8] {
        let control = command[2] >> 6, describes = command[1] & 0x08 == 0
        if control == 3 { throw .noSavedValues }
        let pages = try pages(command[2] & 0x3F)

        // Device-specific parameter: a disk's write protection; a CD-ROM has no such bit.
        var answer: [UInt8] = []
        answer.reserveCapacity(12 + 24 * pages.count)
        answer += [0, 0, isDisk && !isWritable ? 0x80 : 0, describes ? 8 : 0]
        if describes {
            // A count that does not fit the field's 24 bits is 0: all the unit's blocks.
            answer.append(bigEndian: blockCount < 1 << 24 ? blockCount : 0, bytes: 4)
            answer.append(bigEndian: blockSize, bytes: 4)
        }
        for page in pages {
            // Changeable values are a mask, and nothing here can be changed.
            answer += control == 1 ? page.prefix(2) + [UInt8](repeating: 0, count: page.count - 2) : page
        }
        answer[0] = UInt8(answer.count - 1)
        return answer
    }

    private func pages(_ code: UInt8) throws(Sense) -> [[UInt8]] {
        switch code {
        case 0x00: return []                    // the header and block descriptor alone (note 77)
        case 0x3F: return isDisk ? [formatDevice, geometry] : []
        case 0x03 where isDisk: return [formatDevice]
        case 0x04 where isDisk: return [geometry]
        default: throw .invalidField
        }
    }

    /// Format device page (9.3.3.3): one zone, no alternates, soft sectors in ascending order.
    private var formatDevice: [UInt8] {
        var page: [UInt8] = [3, 22, 0, 0, 0, 0, 0, 0, 0, 0]
        page.append(bigEndian: Self.trackBytes / blockSize, bytes: 2)
        page.append(bigEndian: blockSize, bytes: 2)
        page += [0, 1]                          // interleave: consecutive blocks follow one another
        return page + [0, 0, 0, 0, 0x80, 0, 0, 0]   // soft sectors; table 164 leaves no "neither"
    }

    /// Rigid disk drive geometry page (9.3.3.7): every block lies on a cylinder; write
    /// precompensation and reduced write current start at the cylinder count, which is off.
    private var geometry: [UInt8] {
        let cylinderBlocks = Self.trackBytes / blockSize * Self.heads
        let cylinders = min((blockCount + cylinderBlocks - 1) / cylinderBlocks, 0xFF_FFFF)
        var page: [UInt8] = [4, 22]
        page.append(bigEndian: cylinders, bytes: 3)
        page.append(UInt8(Self.heads))
        page.append(bigEndian: cylinders, bytes: 3)
        page.append(bigEndian: cylinders, bytes: 3)
        page += [0, 0, 0, 0, 0, 0, 0, 0]
        page.append(bigEndian: Self.turnsAMinute, bytes: 2)
        return page + [0, 0]
    }
}
