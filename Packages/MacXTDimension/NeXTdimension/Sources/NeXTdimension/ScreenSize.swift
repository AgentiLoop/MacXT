import Foundation

/// A picture size the NeXTdimension can be asked to drive.
public struct ScreenSize: Hashable, Codable, Sendable {
    public let width: Int
    public let height: Int

    public init(width: Int, height: Int) {
        (self.width, self.height) = (width, height)
    }

    /// The board's own 1120 × 832 MegaPixel picture.
    public static let standard = Self(width: 1120, height: 832)
    /// A modern 1080p picture, which needs bigger video memory and patched software.
    public static let hd = Self(width: 1920, height: 1080)
    public static let all: [Self] = [.standard, .hd]

    /// For menus: "1120 × 832".
    public var name: String { [width, height].map(String.init).joined(separator: " × ") }
    /// For the command line: "1120x832".
    public var option: String { [width, height].map(String.init).joined(separator: "x") }
}

// MARK: - Geometry

public extension DimensionBoard {
    /// Pixels in one row of the standard board's video memory (wider than the 1120 shown).
    static let videoRowPixels = 1152

    static func rowPixels(_ screen: ScreenSize) -> Int {
        screen == .standard ? videoRowPixels : screen.width
    }

    /// Video memory big enough for the picture plus a few spare bytes, as a power of two,
    /// never less than the board's 4 MiB.
    static func videoMemoryBytes(_ screen: ScreenSize) -> Int {
        let wanted = rowPixels(screen) * 4 * screen.height + 16
        var size = 4 << 20
        while size < wanted { size <<= 1 }
        return size
    }

    static func banks(_ screen: ScreenSize) -> [Int] {
        screen == .standard ? defaultBanks : Array(repeating: 16, count: 4)
    }
}

// MARK: - Teaching guest software a bigger screen

/// One i860 instruction in the ND kernel that hard-codes the standard screen, and what it
/// must become. Only the 16-bit immediate changes.
private struct KernelConstant {
    let original: UInt32
    let immediate: UInt32
    var replacement: UInt32 { original & 0xFFFF_0000 | immediate }
}

public extension DimensionBoard {
    /// Rewrites the five screen constants of the ND kernel already loaded in main memory.
    /// Each instruction must appear exactly once in the first megabyte, else nothing changes.
    mutating func describeScreenToKernel() -> Bool {
        let extent = UInt32(vramBytes >> 16), row = UInt32(rowPixels)
        guard extent <= 0xFFFF, row * 4 <= 0xFFFF else { return false }
        let constants = [
            KernelConstant(original: 0xEC15_0040, immediate: extent),
            KernelConstant(original: 0xEC13_0040, immediate: extent),
            KernelConstant(original: 0xE415_1200, immediate: row * 4),
            KernelConstant(original: 0xE41C_0480, immediate: row),
            KernelConstant(original: 0xE410_0480, immediate: row),
        ]
        let byWord = Dictionary(uniqueKeysWithValues: constants.enumerated().map { ($1.original, $0) })
        return withMainMemory { memory -> Bool in
            let words = memory.bindMemory(to: UInt32.self).prefix(1 << 18)
            var hits = [Int: [Int]]()
            for (index, raw) in zip(words.indices, words) {
                let word = UInt32(bigEndian: raw)
                guard (0x39...0x3B).contains(word >> 26), word >> 26 != 0x3A,
                      let which = byWord[word] else { continue }
                hits[which, default: []].append(index)
            }
            guard constants.indices.allSatisfy({ hits[$0]?.count == 1 }) else { return false }
            for (which, places) in hits {
                words.base[places[0]] = constants[which].replacement.bigEndian
            }
            return true
        }
    }

    /// Changes the screen size a NeXTSTEP 3.3 or OPENSTEP 4.2 ND Window Server driver
    /// registers (pushed as PEA 832; PEA 1120 before a known call sequence).
    static func describingScreen(_ screen: ScreenSize, inDriver data: inout Data) {
        guard screen.width < 0x8000, screen.height < 0x8000 else { return }
        let pushes: [UInt8] = [0x48, 0x78, 0x03, 0x40, 0x48, 0x78, 0x04, 0x60, 0x42, 0xA7]
        let tails: [[UInt8]] = [[0x2F, 0x02, 0x2F, 0x0A], [0x32, 0x42, 0x2F, 0x09, 0x2F, 0x0A]]
        let bytes = [UInt8](data)
        var cursor = bytes.startIndex
        while let found = bytes[cursor...].firstRange(of: pushes) {
            cursor = found.lowerBound + 1
            let after = bytes[found.upperBound...]
            guard tails.contains(where: { after.starts(with: $0) }) else { continue }
            let at = data.startIndex + found.lowerBound
            for (offset, value) in [(2, screen.height), (6, screen.width)] {
                data[at + offset] = UInt8(value >> 8)
                data[at + offset + 1] = UInt8(value & 0xFF)
            }
        }
    }
}
