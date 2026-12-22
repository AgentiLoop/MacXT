// The processor name NeXTSTEP shows (Workspace Info panel, hostinfo), changed in guest memory
// from 68040 to 68060 when MacXT runs its MC68060 core. MacXT's own patch, like BoardClock.
// Manual: none. The kernel keeps only cpu_subtype 2 (MC68040) in machine_slot[0]; the name
//   comes from tables in the text of /usr/shlib/libsys_s.B.shlib, read with ufs.py from
//   boot/nextstep33-hd.img: slot_name's "MC680x0\0" "68030\0" "68040\0" "VAX" and
//   NXArchInfo's "Motorola 68040\0\0Motorola 68030".

import Foundation

/// The shared library's text pages are shared by every process and sit in physical RAM once
/// read, so changing the digit there changes what every program prints. The subtype itself
/// stays 2, so exec's checks and the "m68040" architecture names are left alone. Nothing on
/// disk is written: a page dropped and read again from disk is found again and changed again.
public enum ProcessorName {
    /// The tables, with the bytes around the name that make each one unique.
    static let tables: [(needle: [UInt8], digit: Int)] = [
        (Array("MC680x0\u{0}68030\u{0}68040\u{0}VAX".utf8), 17),
        (Array("Motorola 68040\u{0}\u{0}Motorola 68030".utf8), 12),
    ]

    private static let sieve = PatternSieve(tables.map(\.needle))

    /// Offsets in `ram` of the '4' of every 68040 name still to change to '6', in order.
    /// Reads only.
    public static func digits(in ram: UnsafeRawBufferPointer) -> [Int] {
        var found: [Int] = []
        sieve.search(ram) { table, offset in
            found.append(offset + tables[table].digit)
            return true
        }
        return found.sorted()
    }

    /// What a changed digit becomes.
    public static let replacement = UInt8(ascii: "6")
}
