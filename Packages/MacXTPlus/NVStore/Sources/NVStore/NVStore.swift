// The clock chip's 32 bytes of RAM, which the NeXT ROM uses as NVRAM (boot command, verbose
// switch, memory description, brightness), kept in a file between
// runs. Without a file MacXT starts every machine from its defaults; with one, what the
// guest itself changed (at the ROM's NeXT> prompt, say) is there at the next Start.
// The file is the 32 bytes as the chip holds them, checksum included, nothing else.
// From this module's CLEANROOM_SPEC.md, Part 3.
// Manual: Motorola MC68HC68T1 data sheet for the chip's 32 bytes of RAM; the ROM's checksum
//   over them is in no manual held (Packages/MacXTChips/Clock/CLEANROOM_SPEC.md 3.2, [compat]).

import Foundation

public enum NVStore {
    public static let size = 32

    /// The bytes in `url`, or nil when there is no such file or it is not 32 bytes long or
    /// its checksum does not hold (the ROM would refuse them and start from scratch anyway).
    public static func load(_ url: URL) -> [UInt8]? {
        guard let data = try? Data(contentsOf: url), data.count == size else { return nil }
        let bytes = [UInt8](data)
        return checksumHolds(bytes) ? bytes : nil
    }

    /// Writes the bytes, replacing the file in one step. Bytes that are not 32 long are not kept.
    public static func save(_ bytes: [UInt8], to url: URL) throws {
        guard bytes.count == size else { return }
        try Data(bytes).write(to: url, options: .atomic)
    }

    /// The ROM's check: the stored word must match the nonzero complement of the first 15 words.
    public static func checksumHolds(_ bytes: [UInt8]) -> Bool {
        guard bytes.count == size else { return false }
        var sum = stride(from: 0, to: size - 2, by: 2).reduce(0) { $0 + (Int(bytes[$1]) << 8 | Int(bytes[$1 + 1])) }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        let computed = 0xFFFF - sum
        let stored = Int(bytes[30]) << 8 | Int(bytes[31])
        return computed != 0 && computed == stored
    }
}
