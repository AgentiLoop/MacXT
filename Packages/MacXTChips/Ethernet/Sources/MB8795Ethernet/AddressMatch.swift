// Which frames the receiver takes. An address is six bytes; here it is one number, the first byte
// on top, so that every rule of the data sheet is a mask and a comparison. Manual: Fujitsu MB8795B
// data sheet, Receive Mode (bits 1-0 and 4) and Node ID. CLEANROOM_SPEC.md, 3.5.

struct AddressMatch {
    /// The receive mode register, as written. The turbo boards' software sets bit 7 with the mode
    /// ($82, $A2; NetBSD writes $81 and $82) and sets it again when it finds it clear: the
    /// receiver's enable, which that controller takes away itself. Here it is not looked at: a
    /// mode other than 0 was never seen without it.
    var mode: UInt8 = 0
    private var node: UInt64 = 0

    private static let broadcast: UInt64 = 0xFFFF_FFFF_FFFF
    /// The group bit: the lowest of an address's first byte.
    private static let multicast: UInt64 = 0x0100_0000_0000
    private static let firstFive: UInt64 = 0xFFFF_FFFF_FF00
    private static let firstThree: UInt64 = 0xFFFF_FF00_0000

    /// The node address, a byte at a time as the registers have it.
    subscript(index: Int) -> UInt8 {
        get { UInt8(truncatingIfNeeded: node >> Self.shift(index)) }
        set { node = node & ~(0xFF << Self.shift(index)) | UInt64(newValue) << Self.shift(index) }
    }

    private static func shift(_ index: Int) -> UInt64 { UInt64(40 - 8 * index) }

    func takes(_ frame: [UInt8]) -> Bool {
        guard frame.count >= 6 else { return false }
        let choice = mode & 0x03
        if choice == 0 || choice == 3 { return choice == 3 }

        let destination = frame[..<6].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        // "Address size" reduces the match to five bytes.
        let compared = mode & 0x10 != 0 ? Self.firstFive : Self.broadcast
        if (destination ^ node) & compared == 0 || destination == Self.broadcast { return true }
        guard destination & Self.multicast != 0 else { return false }
        // Mode 2 takes every multicast; mode 1 those "which match the first three bytes of the
        // Node ID".
        return choice == 2 || destination & Self.firstThree & ~Self.multicast == node & Self.firstThree
    }
}
