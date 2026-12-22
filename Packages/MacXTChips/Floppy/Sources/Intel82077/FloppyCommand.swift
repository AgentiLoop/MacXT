// The commands the guests give, out of the bytes they are made of. Manual: Intel 82077SL data
// sheet, 6.0 and its command tables. CLEANROOM_SPEC.md, 3.5.

enum FloppyCommand {
    case specify(stepRate: Int)
    case perpendicularMode
    case configure(impliedSeek: Bool, polling: Bool)
    case senseInterrupt
    case recalibrate
    case seek(cylinder: Int)
    case readID(head: Int)
    case transfer(writing: Bool, head: Int, address: SectorAddress, last: Int)
    case format(head: Int, size: UInt8, sectors: Int, fill: UInt8)

    /// The address a sector carries on the disk.
    struct SectorAddress {
        var cylinder: Int, head: Int, sector: Int
        /// 2 for the 512 bytes every sector has here.
        var size: UInt8

        /// The four bytes as a command and FORMAT TRACK's data have them.
        init(_ bytes: some Collection<UInt8>) {
            let bytes = Array(bytes)
            (cylinder, head, sector, size) = (Int(bytes[0]), Int(bytes[1]), Int(bytes[2]), bytes[3])
        }
    }

    /// The bytes a command has, its first included; nil if no guest was seen to give it. The first
    /// byte is taken whole: multi-track, skip and FM are other commands.
    static func length(_ first: UInt8) -> Int? {
        switch first {
        case 0x08: return 1
        case 0x07, 0x12, 0x4A: return 2
        case 0x03, 0x0F: return 3
        case 0x13: return 4
        case 0x4D: return 6
        case 0x45, 0x46: return 9
        default: return nil
        }
    }

    init(_ bytes: [UInt8]) throws(Floppy.Unsupported) {
        switch bytes[0] {
        case 0x03:
            if bytes[2] & 0x01 != 0 { throw .nonDMA }
            self = .specify(stepRate: Int(bytes[1] >> 4))
        case 0x08: self = .senseInterrupt
        case 0x12: self = .perpendicularMode
        case 0x13: self = .configure(impliedSeek: bytes[2] & 0x40 != 0, polling: bytes[2] & 0x10 == 0)
        default:
            // The others name a drive and a head in their second byte.
            let drive = bytes[1] & 0x03, head = Int(bytes[1] >> 2 & 1)
            if drive != 0 { throw .drive(drive) }
            switch bytes[0] {
            case 0x07: self = .recalibrate
            case 0x0F: self = .seek(cylinder: Int(bytes[2]))
            case 0x4A: self = .readID(head: head)
            case 0x45, 0x46: self = .transfer(writing: bytes[0] == 0x45, head: head, address: SectorAddress(bytes[2..<6]), last: Int(bytes[6]))
            case 0x4D: self = .format(head: head, size: bytes[2], sectors: Int(bytes[3]), fill: bytes[5])
            default: throw .command(bytes[0])
            }
        }
    }
}
