// Why a command failed: the sense key and additional sense code a target keeps until the
// initiator asks for them. Manual: ANSI X3.131-1994 (SCSI-2), 8.2.14 and its sense tables.
// CLEANROOM_II.md, 4.2.

/// Thrown by whatever finds a command at fault; the target keeps the last one.
struct Sense: Error, Equatable {
    var key: UInt8 = 0
    var code: UInt8 = 0
    /// The block at fault, for the errors that have one.
    var address: UInt32?

    static let none = Sense()
    static let notReady = Sense(key: 2, code: 0x04)
    static let unknownCommand = Sense(key: 5, code: 0x20)
    static let invalidField = Sense(key: 5, code: 0x24)
    static let absentUnit = Sense(key: 5, code: 0x25)
    static let noSavedValues = Sense(key: 5, code: 0x39)
    static let wasReset = Sense(key: 6, code: 0x29)
    static let writeProtected = Sense(key: 7, code: 0x27)

    static func outOfRange(_ block: Int) -> Sense { Sense(key: 5, code: 0x21, address: UInt32(truncatingIfNeeded: block)) }
    static func unreadable(_ block: Int) -> Sense { Sense(key: 3, code: 0x11, address: UInt32(truncatingIfNeeded: block)) }
    static func unwritable(_ block: Int) -> Sense { Sense(key: 3, code: 0x03, address: UInt32(truncatingIfNeeded: block)) }

    /// REQUEST SENSE's answer, in fixed format.
    var report: [UInt8] {
        let block = address ?? 0
        return [address == nil ? 0x70 : 0xF0, 0, key,
                UInt8(block >> 24), UInt8(block >> 16 & 0xFF), UInt8(block >> 8 & 0xFF), UInt8(block & 0xFF),
                10, 0, 0, 0, 0, code, 0, 0, 0, 0, 0]
    }
}

extension [UInt8] {
    mutating func append(bigEndian value: Int, bytes count: Int) {
        for shift in stride(from: (count - 1) * 8, through: 0, by: -8) { append(UInt8(truncatingIfNeeded: value >> shift)) }
    }
}
