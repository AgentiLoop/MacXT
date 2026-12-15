// Clean-room Brooktree Bt463 MPU interface, written from CLEANROOM_SPEC.md only.

/// What lives behind the register port at one internal address.
private enum Cell: Equatable {
    case none
    case identity(UInt8)      // fixed read value, writes dropped
    case narrow(Int)          // one byte per access, compact storage slot
    case wide(Int)            // three bytes (R, G, B lanes) per access
    case window(Int)          // three bytes through the shared latch

    init(_ address: Int) {
        switch address {
        case 0x200: self = .identity(0x2A)
        case 0x220: self = .identity(0x0A)
        case 0x300...0x30F: self = .window(address - 0x300 + 16)
        case 0x100...0x101: self = .wide(address - 0x100)
        case 0x20E...0x20F: self = .wide(address - 0x20E + 14)
        case 0x201...0x203: self = .narrow(address - 0x201 + 2)
        case 0x205...0x20D: self = .narrow(address - 0x205 + 5)
        default: self = .none
        }
    }

    var cycles: Int {
        switch self {
        case .none: 0
        case .identity, .narrow: 1
        case .wide, .window: 3
        }
    }
}

/// The 12-bit address counter with its byte-within-entry position.
private struct Cursor {
    var address = 0
    var phase = 0

    var lane: Int { phase * 8 }

    mutating func step(cycles: Int) {
        phase += 1
        guard phase >= cycles else { return }
        phase = 0
        address = (address + 1) & 0xFFF
    }
}

private extension UInt32 {
    func byte(at shift: Int) -> UInt8 { UInt8(truncatingIfNeeded: self >> UInt32(shift)) }
    func replacing(byte: UInt8, at shift: Int) -> UInt32 {
        self & ~(0xFF << UInt32(shift)) | UInt32(byte) << UInt32(shift)
    }
}

public struct Bt463 {
    private static let paletteEntries = 0x210

    private var cursor = Cursor()
    private var latch: UInt32 = 0
    private var words = [UInt32](repeating: 0, count: 32)
    private var colours = [UInt8](repeating: 0, count: 0x210 * 3)

    public init() {}

    public mutating func readByte(_ register: UInt32) -> UInt8 {
        access(port: Int(register & 3), writing: nil)
    }

    public mutating func writeByte(_ value: UInt8, register: UInt32) {
        _ = access(port: Int(register & 3), writing: value)
    }

    private mutating func access(port: Int, writing value: UInt8?) -> UInt8 {
        switch port {
        case 0, 1:
            let shift = port * 8
            if let value {
                let keep = port == 0 ? 0xF00 : 0x0FF
                let incoming = port == 0 ? Int(value) : Int(value & 0x0F) << 8
                cursor.address = cursor.address & keep | incoming
            }
            cursor.phase = 0
            return value ?? UInt8(truncatingIfNeeded: cursor.address >> shift)
        case 2:
            return registerPort(value)
        default:
            return palettePort(value)
        }
    }

    private mutating func palettePort(_ value: UInt8?) -> UInt8 {
        defer { cursor.step(cycles: 3) }
        guard cursor.address < Self.paletteEntries else { return 0 }
        let slot = cursor.address * 3 + cursor.phase
        if let value { colours[slot] = value }
        return colours[slot]
    }

    private mutating func registerPort(_ value: UInt8?) -> UInt8 {
        let cell = Cell(cursor.address)
        guard cell != .none else { return 0 }
        defer { cursor.step(cycles: cell.cycles) }
        switch cell {
        case .none:
            return 0
        case .identity(let fixed):
            return fixed
        case .narrow(let index), .wide(let index):
            let shift = cell.cycles == 1 ? 0 : cursor.lane
            if let value { words[index] = words[index].replacing(byte: value, at: shift) }
            return words[index].byte(at: shift)
        case .window(let index):
            if let value {
                if cursor.phase == 0 { latch = 0 }
                latch = latch.replacing(byte: value, at: cursor.lane)
                if cursor.phase == 2 { words[index] = latch }
            } else if cursor.phase == 0 {
                latch = words[index]
            }
            return latch.byte(at: cursor.lane)
        }
    }
}
