// Bank sizes and address decoding adapted from MacXT2's MachineConfiguration.swift and
// NeXTMotherboard.swift. The donor cites ROM sizing routines for the sizes, mirrors and
// empty-bank address readback; these are compatibility rules, not a hardware manual.

/// Four fixed address windows, each holding a full, smaller mirrored, or empty RAM bank.
public struct RAMBanks: Sendable, Equatable {
    public enum InvalidLayout: Error { case bankSizes }

    public let megabytes: [Int]
    public let windowBytes: Int
    public let installedBytes: Int
    public let isFull: Bool

    public init(megabytes: [Int]? = nil, color: Bool, turbo: Bool) throws {
        let sizes = turbo ? [32, 8, 2] : color ? [8, 2] : [16, 4, 1]
        let banks = megabytes ?? Array(repeating: sizes[0], count: 4)
        guard banks.count == 4, banks.allSatisfy({ $0 == 0 || sizes.contains($0) }) else {
            throw InvalidLayout.bankSizes
        }
        self.megabytes = banks
        windowBytes = sizes[0] << 20
        installedBytes = banks.reduce(0, +) << 20
        isFull = banks.allSatisfy { $0 == sizes[0] }
    }

    public var addressBytes: Int { windowBytes * 4 }

    /// A contiguous backing-array span. Nil for empty banks, out-of-range addresses or
    /// an access crossing a mirror/bank boundary; callers can split those into bytes.
    public func index(offset: Int, count: Int = 1) -> Int? {
        guard offset >= 0, count > 0, offset < addressBytes, count <= addressBytes - offset else { return nil }
        let stretch = stretch(at: offset, upTo: count)
        return stretch.length == count ? stretch.index : nil
    }

    /// The pieces of the backing array behind `count` bytes from `offset`, in order; nil if any of
    /// them has no memory behind it.
    public func pieces(offset: Int, count: Int) -> [Range<Int>]? {
        guard offset >= 0, count > 0, offset < addressBytes, count <= addressBytes - offset else { return nil }
        var pieces: [Range<Int>] = [], at = offset
        while at < offset + count {
            let (index, length) = stretch(at: at, upTo: offset + count - at)
            guard let index else { return nil }
            pieces.append(index..<index + length)
            at += length
        }
        return pieces
    }

    /// The longest run from an offset, `count` bytes at most, that is one piece of the backing
    /// array, or one piece of nothing (`index` nil) in an empty bank. The caller keeps the run
    /// within the four windows.
    func stretch(at offset: Int, upTo count: Int) -> (index: Int?, length: Int) {
        if isFull { return (offset, count) }
        let bank = offset / windowBytes, into = offset % windowBytes
        let size = megabytes[bank] << 20
        guard size != 0 else { return (nil, min(count, windowBytes - into)) }
        let within = into & (size - 1)
        return (bank * windowBytes + within, min(count, size - within))
    }

    /// Empty-bank longwords read as their aligned physical addresses: by that the ROM knows a bank
    /// is empty (Rev 2.5 v66, $010042EA, as MacXT2 cites it).
    public static func emptyByte(at address: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: (address & ~3) >> ((3 - (address & 3)) * 8))
    }
}
