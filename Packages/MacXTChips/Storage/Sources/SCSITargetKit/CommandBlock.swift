// A command descriptor block: the bytes an initiator sends to say what it wants. Manual: ANSI
// X3.131-1994 (SCSI-2), 7.2 and the command descriptions of clauses 8, 9 and 14.
// CLEANROOM_II.md, 4.3 and 4.4.

struct CommandBlock {
    enum Operation: UInt8 {
        case testUnitReady = 0x00, requestSense = 0x03, formatUnit = 0x04, read6 = 0x08, write6 = 0x0A
        case inquiry = 0x12, modeSense = 0x1A, startStopUnit = 0x1B
        case readCapacity = 0x25, read10 = 0x28, write10 = 0x2A

        /// The top three bits of an operation code are its group, and the group sets the length.
        var length: Int { rawValue >> 5 == 0 ? 6 : 10 }

        /// These two answer for a unit that is not there, and in the way of a unit attention.
        var isAlwaysAnswered: Bool { self == .inquiry || self == .requestSense }

        /// The bits that are reserved, or ask for something not offered here: bytes 1 to 8 of the
        /// command, as `fields` has them.
        var reserved: UInt64 {
            switch self {
            case .testUnitReady: return 0x1FFF_FFFF_0000_0000
            case .requestSense, .inquiry: return 0x1FFF_FF00_0000_0000
            case .formatUnit: return 0x1F00_0000_0000_0000
            case .modeSense: return 0x1700_FF00_0000_0000
            case .startStopUnit: return 0x1EFF_FFFC_0000_0000
            case .readCapacity: return 0x1FFF_FFFF_FFFF_FFFF
            case .read10, .write10: return 0x1F00_0000_00FF_0000
            case .read6, .write6: return 0
            }
        }
    }

    let operation: Operation
    /// Bytes 1 to 8 as one number, byte 1 at the top; those a command does not have are 0. Every
    /// field is a shift away.
    private let fields: UInt64

    init(_ bytes: [UInt8]) throws(Sense) {
        guard let code = bytes.first else { throw .invalidField }
        guard let operation = Operation(rawValue: code) else { throw .unknownCommand }
        // The last byte is the control byte: no linked commands here.
        guard bytes.count == operation.length, bytes[bytes.count - 1] == 0 else { throw .invalidField }
        var fields: UInt64 = 0
        for index in 1..<(bytes.count - 1) { fields |= UInt64(bytes[index]) << (8 * (8 - index)) }
        self.operation = operation
        self.fields = fields
    }

    subscript(index: Int) -> UInt8 { UInt8(truncatingIfNeeded: fields >> (8 * (8 - index))) }

    /// The logical unit.
    var unit: UInt8 { self[1] >> 5 }

    func requireReservedBitsClear() throws(Sense) {
        if fields & operation.reserved != 0 { throw .invalidField }
    }

    /// The first block and the number of blocks of a read or write. Only the six-byte commands
    /// have a way to say 256: 0.
    var extent: (address: Int, count: Int) {
        if operation.length == 6 {
            return (Int(fields >> 40 & 0x1F_FFFF), self[4] == 0 ? 256 : Int(self[4]))
        }
        return (Int(fields >> 24 & 0xFFFF_FFFF), Int(fields & 0xFFFF))
    }
}
