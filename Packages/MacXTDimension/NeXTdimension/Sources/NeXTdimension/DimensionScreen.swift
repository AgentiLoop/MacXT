// The board's screen geometry and guest patches from CLEANROOM_II.md, sections 4.1 and 4.9–4.10.
// Manual: none held for the NeXTdimension. The standard geometry (1152-pixel rows of which
//   1120 are shown, 4 MiB of video memory) is in CLEANROOM_II.md section 2 and 4.1; the kernel
//   and Window Server driver patches for other sizes are MacXT's own, not NeXT's
//   (CLEANROOM_SPEC.md 3.11, [compat]). `ScreenSize` itself is GuestScreen's (MacXTHost).
import Foundation
import GuestScreen

public extension DimensionBoard {
    static let videoRowPixels = 1152
    static func rowPixels(_ screen: ScreenSize) -> Int {
        screen == .standard ? videoRowPixels : screen.width
    }
    static func videoMemoryBytes(_ screen: ScreenSize) -> Int {
        let required = rowPixels(screen) * 4 * screen.height + 16
        var capacity = screen == .standard ? 4 << 20 : 16 << 20
        while capacity < required { capacity *= 2 }
        return capacity
    }
    static func banks(_ screen: ScreenSize) -> [Int] {
        screen == .standard ? defaultBanks : [16, 16, 16, 16]
    }

    mutating func describeScreenToKernel() -> Bool {
        let extent = vramBytes >> 16
        let stride = rowPixels * 4
        guard extent <= 0xFFFF, stride <= 0xFFFF else { return false }
        let originals: [UInt32] = [0xEC150040, 0xEC130040, 0xE4151200, 0xE41C0480, 0xE4100480]
        let replacements = [extent, extent, stride, rowPixels, rowPixels]
        return withMainMemory { memory in
            var locations = [Int](repeating: -1, count: originals.count)
            var counts = [Int](repeating: 0, count: originals.count)
            for offset in Swift.stride(from: 0, to: 1 << 20, by: 4) {
                let word = UInt32(bigEndian: memory.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                if let index = originals.firstIndex(of: word) {
                    counts[index] += 1
                    locations[index] = offset
                }
            }
            guard counts.allSatisfy({ $0 == 1 }) else { return false }
            for index in originals.indices {
                let word = originals[index] & 0xFFFF0000 | UInt32(replacements[index])
                memory.storeBytes(of: word.bigEndian, toByteOffset: locations[index], as: UInt32.self)
            }
            return true
        }
    }

    static func describingScreen(_ screen: ScreenSize, inDriver data: inout Data) {
        guard screen.width < 0x8000, screen.height < 0x8000 else { return }
        let source = [UInt8](data)
        let prefix: [UInt8] = [0x48, 0x78, 0x03, 0x40, 0x48, 0x78, 0x04, 0x60, 0x42, 0xA7]
        let tails: [[UInt8]] = [[0x2F, 0x02, 0x2F, 0x0A], [0x32, 0x42, 0x2F, 0x09, 0x2F, 0x0A]]
        guard source.count >= 14 else { return }
        for offset in 0...(source.count - 14) {
            guard source[offset..<offset + 10].elementsEqual(prefix),
                  tails.contains(where: { offset + 10 + $0.count <= source.count && source[offset + 10..<offset + 10 + $0.count].elementsEqual($0) }) else { continue }
            let base = data.startIndex + offset
            data[base + 2] = UInt8(truncatingIfNeeded: screen.height >> 8)
            data[base + 3] = UInt8(truncatingIfNeeded: screen.height)
            data[base + 6] = UInt8(truncatingIfNeeded: screen.width >> 8)
            data[base + 7] = UInt8(truncatingIfNeeded: screen.width)
        }
    }

    /// The same for bytes read from a disk straight into the guest's memory.
    static func describingScreen(_ screen: ScreenSize, inDriver bytes: UnsafeMutableRawBufferPointer) {
        var data = Data(bytes)
        describingScreen(screen, inDriver: &data)
        bytes.copyBytes(from: data)
    }
}
