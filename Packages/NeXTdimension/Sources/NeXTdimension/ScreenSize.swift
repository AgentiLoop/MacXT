// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import Foundation

public struct ScreenSize: Hashable, Codable, Sendable {
    public init(width: Int, height: Int) { self.width = width; self.height = height }
    public let width: Int
    public let height: Int
    public static let standard = ScreenSize(width: 1120, height: 832)
    public static let hd = ScreenSize(width: 1920, height: 1080)
    /// The sizes on offer, in the order of Machine > Screen Size.
    public static let all = [standard, hd]

    /// As the menu names it: "1920 × 1080".
    public var name: String { "\(width) × \(height)" }
    /// As `--screen` names it: "1920x1080".
    public var option: String { "\(width)x\(height)" }
}


public extension DimensionBoard {
    /// Pixels in a row of NeXT's board's video memory, of which 1120 are shown.
    static let videoRowPixels = 1152

    /// Pixels in a row of the video memory of a board with that screen.
    static func rowPixels(_ screen: ScreenSize) -> Int { screen == .standard ? videoRowPixels : screen.width }

    /// Bytes of video memory a board with that screen has: 4 MiB as NeXT's, or what
    /// holds the picture at 32 bits a pixel, in a power of two.
    static func videoMemoryBytes(_ screen: ScreenSize) -> Int {
        let needed = rowPixels(screen) * 4 * screen.height + 16
        return max(4 << 20, 1 << (Int.bitWidth - (needed - 1).leadingZeroBitCount))
    }

    /// Megabytes in the four main memory banks of a board with that screen: NeXT's 32, or
    /// for a bigger screen all four banks full, 64. NeXTSTEP 3.3 finds and reports them;
    /// how much of them a bigger screen's windows take was not measured.
    static func banks(_ screen: ScreenSize) -> [Int] { screen == .standard ? defaultBanks : [16, 16, 16, 16] }

    /// Gives NeXT's kernel for the board's i860, as the host has loaded it into main
    /// memory, this board's video memory instead of NeXT's. The kernel has three things
    /// built in, each in instructions that occur once in it (NeXTSTEP 3.3, the kernel
    /// inside NDserver; addresses are the kernel's own):
    ///
    /// - the extent of video memory that it maps, 4 MiB: `orh 0x40,r0,r21` and
    ///   `orh 0x40,r0,r19` ($F8002D38, $F8002D60);
    /// - the bytes in a row of the screen's bitmap, 4608: `or 0x1200,r0,r21` ($F8002E94);
    /// - the pixels in a row where it draws the pointer, 1152: `or 0x480,r0,r28` and
    ///   `or 0x480,r0,r16` ($F8008D34, $F8008F08).
    ///
    /// The size of the screen itself is not in the kernel: the host's driver sends it
    /// (`describingScreen(_:inDriver:)`). False, and nothing is changed, unless each of
    /// the five instructions is found exactly once.
    mutating func describeScreenToKernel() -> Bool {
        let extent = UInt32(vramBytes >> 16), row = UInt32(rowPixels)
        guard extent <= 0xFFFF, row * 4 <= 0xFFFF else { return false }
        let changes: [(instruction: UInt32, replacement: UInt32)] = [
            (0xEC15_0040, 0xEC15_0000 | extent), (0xEC13_0040, 0xEC13_0000 | extent),
            (0xE415_1200, 0xE415_0000 | row * 4),
            (0xE41C_0480, 0xE41C_0000 | row), (0xE410_0480, 0xE410_0000 | row),
        ]
        return withMainMemory { ram in
            // The kernel's instructions are at the start of the first bank, a megabyte
            // of them at most. (They are in pairs with the second one first, which makes
            // no difference to a search for one.)
            guard let base = ram.baseAddress else { return false }
            let words = base.bindMemory(to: UInt32.self, capacity: 1 << 18)
            var found = [[Int]](repeating: [], count: changes.count)
            for index in 0..<1 << 18 {
                let word = UInt32(bigEndian: words[index])
                guard word >> 26 == 0x39 || word >> 26 == 0x3B else { continue } // or, orh with an immediate
                for (change, entry) in changes.enumerated() where entry.instruction == word { found[change].append(index) }
            }
            guard found.allSatisfy({ $0.count == 1 }) else { return false }
            for (change, entry) in changes.enumerated() { words[found[change][0]] = entry.replacement.bigEndian }
            return true
        }
    }

    /// NeXTSTEP's driver for the board in the Window Server (NeXTdimension.psdrvr/reloc)
    /// registers each board's screen with the size built in: `PEA 832; PEA 1120;
    /// CLR.L -(SP)`, then the slot and the driver, the arguments of `NXRegisterScreen`:
    /// `MOVE.L D2,-(SP); MOVE.L A2,-(SP)` in NeXTSTEP 3.3's driver and `MOVEA.W D2,A1;
    /// MOVE.L A1,-(SP); MOVE.L A2,-(SP)` in OPENSTEP 4.2's. This puts `screen` there in
    /// what was read from a disk, if the instructions are in it. The Window Server and
    /// the i860's kernel take the size from that.
    static func describingScreen(_ screen: ScreenSize, inDriver data: inout Data) {
        let sizes: [UInt8] = [0x48, 0x78, 0x03, 0x40, 0x48, 0x78, 0x04, 0x60, 0x42, 0xA7]
        let registrations: [[UInt8]] = [sizes + [0x2F, 0x02, 0x2F, 0x0A], sizes + [0x32, 0x42, 0x2F, 0x09, 0x2F, 0x0A]]
        guard screen.width < 0x8000, screen.height < 0x8000 else { return }
        var from = data.startIndex
        while let range = data.range(of: Data(sizes), in: from..<data.endIndex) {
            from = range.upperBound
            guard registrations.contains(where: { data[range.lowerBound...].starts(with: $0) }) else { continue }
            data[range.lowerBound + 2] = UInt8(screen.height >> 8)
            data[range.lowerBound + 3] = UInt8(screen.height & 0xFF)
            data[range.lowerBound + 6] = UInt8(screen.width >> 8)
            data[range.lowerBound + 7] = UInt8(screen.width & 0xFF)
        }
    }
}
