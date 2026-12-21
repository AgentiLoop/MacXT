// Bank geometry and address decoding adapted from MacXT2's MachineConfiguration.swift
// and NeXTMotherboard.swift. The donor cites ROM sizing routines for the sizes, mirrors
// and empty-bank address readback; these are compatibility rules, not a hardware manual.

/// Four fixed address windows, each holding a full, smaller mirrored, or empty RAM bank.
public struct RAMBanks: Sendable, Equatable {
    public enum InvalidLayout: Error { case bankSizes }

    public let megabytes: [Int]
    public let windowBytes: Int
    public let installedBytes: Int
    public let isFull: Bool
    private let bankBytes: [Int]

    public init(megabytes: [Int]? = nil, color: Bool, turbo: Bool) throws {
        let sizes = turbo ? [32, 8, 2] : color ? [8, 2] : [16, 4, 1]
        let banks = megabytes ?? Array(repeating: sizes[0], count: 4)
        guard banks.count == 4, banks.allSatisfy({ $0 == 0 || sizes.contains($0) }) else {
            throw InvalidLayout.bankSizes
        }
        self.megabytes = banks
        windowBytes = sizes[0] << 20
        bankBytes = banks.map { $0 << 20 }
        installedBytes = bankBytes.reduce(0, +)
        isFull = banks.allSatisfy { $0 == sizes[0] }
    }

    public var addressBytes: Int { windowBytes * 4 }

    /// A contiguous backing-array span. Nil for empty banks, out-of-range addresses or
    /// an access crossing a mirror/bank boundary; callers can split those into bytes.
    public func index(offset: Int, count: Int = 1) -> Int? {
        guard offset >= 0, count > 0, offset < addressBytes, count <= addressBytes - offset else { return nil }
        if isFull { return offset }
        let bank = offset / windowBytes, size = bankBytes[offset / windowBytes]
        guard size != 0 else { return nil }
        let within = offset & (size - 1)
        guard count <= size - within, count <= windowBytes - offset % windowBytes else { return nil }
        return bank * windowBytes + within
    }

    /// Empty-bank longwords read as their aligned physical addresses.
    public static func emptyByte(at address: UInt32) -> UInt8 {
        UInt8(truncatingIfNeeded: (address & ~3) >> ((3 - (address & 3)) * 8))
    }
}
