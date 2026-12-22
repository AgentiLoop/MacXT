// How a command that moves data ends, and the bytes that say so. Manual: Intel 82077SL data
// sheet, 5.3 and 7.0 (status registers 0 to 2). CLEANROOM_SPEC.md, 3.7.

/// Status registers 1 and 2. Anything in them is an abnormal end.
struct Outcome {
    var status1: UInt8 = 0
    var status2: UInt8 = 0

    static let normal = Outcome()
    static let noAddressMark = Outcome(status1: 0x01)
    static let notWritable = Outcome(status1: 0x02)
    static let noSuchSector = Outcome(status1: 0x04)
    static let wrongCylinder = Outcome(status1: 0x04, status2: 0x10)
    static let overrun = Outcome(status1: 0x10)
    static let dataError = Outcome(status1: 0x20, status2: 0x20)
    /// The board gives the chip no terminal count, so this is how a transfer that went well ends.
    static let endOfCylinder = Outcome(status1: 0x80)

    var isNormal: Bool { status1 | status2 == 0 }
}

/// The bytes waiting to be read, eight at most, as one number with the next byte lowest.
struct ResultBytes {
    private var bytes: UInt64 = 0
    private(set) var count = 0

    var isEmpty: Bool { count == 0 }

    init(_ values: UInt8...) {
        precondition(values.count <= 8)
        for value in values.reversed() { bytes = bytes << 8 | UInt64(value) }
        count = values.count
    }

    /// 0 when there is none.
    mutating func next() -> UInt8 {
        guard count > 0 else { return 0 }
        defer { bytes >>= 8; count -= 1 }
        return UInt8(truncatingIfNeeded: bytes)
    }
}
