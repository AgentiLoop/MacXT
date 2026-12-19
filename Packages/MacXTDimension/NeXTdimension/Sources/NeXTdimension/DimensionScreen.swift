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
        data.withUnsafeMutableBytes { describingScreen(screen, inDriver: $0) }
    }

    /// The same for bytes read from a disk straight into the guest's memory, changed in place:
    /// memchr (SIMD) finds each candidate first byte, memcmp checks the rest, and nothing is
    /// copied. The pushes cannot overlap one another (no proper suffix of `screenSizePushes`
    /// begins it), so after a match the search goes on past it. Every disk read goes through
    /// here when the board's screen is not the standard one.
    static func describingScreen(_ screen: ScreenSize, inDriver bytes: UnsafeMutableRawBufferPointer) {
        guard screen.width < 0x8000, screen.height < 0x8000, let driverBytes = bytes.baseAddress else { return }
        // pea $340.w; pea $460.w; clr.l -(a7): the driver pushing height 832 and width 1120.
        let screenSizePushes: [UInt8] = [0x48, 0x78, 0x03, 0x40, 0x48, 0x78, 0x04, 0x60, 0x42, 0xA7]
        let followingArgumentPushes: [[UInt8]] = [[0x2F, 0x02, 0x2F, 0x0A], [0x32, 0x42, 0x2F, 0x09, 0x2F, 0x0A]]
        let lastPossibleStart = bytes.count - (screenSizePushes.count + 4)
        var searchFrom = 0
        while searchFrom <= lastPossibleStart,
              let candidate = memchr(driverBytes + searchFrom, Int32(screenSizePushes[0]), lastPossibleStart - searchFrom + 1) {
            let pushesAt = driverBytes.distance(to: UnsafeMutableRawPointer(candidate))
            guard memcmp(candidate, screenSizePushes, screenSizePushes.count) == 0 else {
                searchFrom = pushesAt + 1
                continue
            }
            let argumentsAt = pushesAt + screenSizePushes.count
            let followedByArguments = followingArgumentPushes.contains { tail in
                argumentsAt + tail.count <= bytes.count && memcmp(driverBytes + argumentsAt, tail, tail.count) == 0
            }
            if followedByArguments {
                bytes[pushesAt + 2] = UInt8(truncatingIfNeeded: screen.height >> 8)
                bytes[pushesAt + 3] = UInt8(truncatingIfNeeded: screen.height)
                bytes[pushesAt + 6] = UInt8(truncatingIfNeeded: screen.width >> 8)
                bytes[pushesAt + 7] = UInt8(truncatingIfNeeded: screen.width)
            }
            searchFrom = argumentsAt
        }
    }
}
