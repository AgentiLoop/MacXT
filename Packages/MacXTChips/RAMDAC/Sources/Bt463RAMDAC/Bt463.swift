// The host's side of a Brooktree Bt463 RAMDAC: an address, and the registers and colours it moves
// over by itself.
//
// Manual: the Bt463's host interface as NetBSD's bt463reg.h gives it from Brooktree's data
//   sheet (the four ports, the register addresses and their numbers of cycles, 528 palette
//   entries). What a guest does with the chip was measured (this module's CLEANROOM_SPEC.md,
//   "Bt463: evidence"): the ROMs and both systems write the address, the palette, the
//   command and mask registers, the window type table and the cursor colours, and read
//   back only the test register, once, in the NeXTdimension's ROM.

public struct Bt463 {
    /// Registers next to each other that take the same number of bytes, one a cycle.
    private struct Bank {
        let addresses: Range<Int>, cycles: Int
        /// Where the first register's bytes are kept; nil for what is only read, as 0.
        let home: Int?
    }

    private static let paletteEntries = 528, entryBytes = 3

    /// The registers there are, by address, their bytes one bank after the other behind the
    /// palette's.
    private static let banks: [Bank] = {
        var home = paletteEntries * entryBytes
        let layout: [(first: Int, count: Int, cycles: Int, isKept: Bool)] = [
            (0x100, 2, 3, true),        // cursor colours
            (0x200, 1, 1, false),       // ID
            (0x201, 3, 1, true),        // commands
            (0x205, 9, 1, true),        // read and blink masks, test
            (0x20E, 2, 3, true),        // input and output signatures
            (0x220, 1, 1, false),       // revision
            (0x300, 16, 3, true)        // window type table
        ]
        return layout.map { bank in
            defer { if bank.isKept { home += bank.count * bank.cycles } }
            return Bank(addresses: bank.first..<(bank.first + bank.count), cycles: bank.cycles, home: bank.isKept ? home : nil)
        }
    }()
    private static let cellCount = banks.reduce(paletteEntries * entryBytes) { $0 + ($1.home == nil ? 0 : $1.addresses.count * $1.cycles) }

    /// The palette and the registers, a byte a cell.
    private var cells = [UInt8](repeating: 0, count: cellCount)
    private var address = 0
    /// The byte of the entry that comes next.
    private var cycle = 0

    public init() {}

    private mutating func moveOn(past cycles: Int) {
        cycle += 1
        if cycle >= cycles {
            cycle = 0
            address = (address + 1) & 0xFFF
        }
    }

    /// The cell the next byte of the colour at the address is for, nil past the last colour.
    private mutating func colorCell() -> Int? {
        defer { moveOn(past: Self.entryBytes) }
        return address < Self.paletteEntries ? address * Self.entryBytes + cycle : nil
    }

    /// The cell the next byte of the register at the address is for, nil if nothing is kept there.
    /// Where there is no register the address stays.
    private mutating func registerCell() -> Int? {
        guard let bank = Self.banks.first(where: { $0.addresses.contains(address) }) else { return nil }
        defer { moveOn(past: bank.cycles) }
        // A register of one byte met in the middle of a colour takes its byte all the same.
        let byte = min(cycle, bank.cycles - 1)
        return bank.home.map { $0 + (address - bank.addresses.lowerBound) * bank.cycles + byte }
    }

    public mutating func readByte(_ register: UInt32) -> UInt8 {
        switch register & 3 {
        case 0: return UInt8(truncatingIfNeeded: address)
        case 1: return UInt8(address >> 8)
        case 2: return registerCell().map { cells[$0] } ?? 0
        default: return colorCell().map { cells[$0] } ?? 0
        }
    }

    public mutating func writeByte(_ value: UInt8, register: UInt32) {
        switch register & 3 {
        case 0: (address, cycle) = (address & 0xF00 | Int(value), 0)
        case 1: (address, cycle) = (address & 0x0FF | Int(value & 0x0F) << 8, 0)
        case 2: if let cell = registerCell() { cells[cell] = value }
        default: if let cell = colorCell() { cells[cell] = value }
        }
    }
}
