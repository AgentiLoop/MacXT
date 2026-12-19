// The NeXTcube and NeXTcube Turbo CPU boards (68040, monochrome): the facts a machine reads
// when it is made, and the 2-bit gray picture their video memory holds. Written from this
// module's CLEANROOM_SPEC.md (Part 3).
// Manual: none held: the project holds no NeXT hardware manual for these boards, and nothing
//   here has been checked against one. Every value is what the NeXT ROMs (Rev 2.5 v66 for the
//   NeXTcube, Rev 3.3 v74 for the Turbo), NeXTSTEP 3.3 and OPENSTEP 4.2 read back or rely
//   on, set down in CLEANROOM_SPEC.md 3.1-3.3 and marked [compat] there. The two system
//   control registers are the exception: their fields are named by the ROMs' own monitor, and
//   the values are those the guests were measured to need (CLEANROOM_SPEC.md 3.4).

import NeXTBoardFacts

/// The cube's two 68040 boards.
public enum CubeBoard {
    private static let megabyte = 1 << 20

    private static let plainBoard = BoardFacts(
        boardName: "NeXTcube", color: false, turbo: false, boardMHz: 25,
        mainMemoryBytes: 64 * megabyte, memoryCode: 0xFB6D, videoMemoryBytes: megabyte / 4,
        videoAddress: 0x0B00_0000, videoWindowBytes: nil, standardRowPixels: 1152, blendsWrites: true,
        hasNextBusSlots: true, chipInBoardSpace: true,
        // CPUrev's upper digit 2: the 68040 cube. ccms 2: 25 MHz.
        systemControl1: 0x0000_2002, scr2Reset: 0, kmsRevision: 0, retraceSource: .videoDMA)

    private static let turboBoard = BoardFacts(
        boardName: "NeXTcube Turbo", color: false, turbo: true, boardMHz: 33,
        mainMemoryBytes: 128 * megabyte, memoryCode: 0x0249, videoMemoryBytes: megabyte / 4,
        videoAddress: 0x0C00_0000, videoWindowBytes: 0x0100_0000, standardRowPixels: 1120, blendsWrites: false,
        hasNextBusSlots: true, chipInBoardSpace: false,
        // 4 where the other boards have their type: the ROM then reads the memory
        // controller's register instead.
        systemControl1: 0x0000_4000, scr2Reset: 0, kmsRevision: 1, retraceSource: .memoryController)

    public static func facts(turbo: Bool) -> BoardFacts { turbo ? turboBoard : plainBoard }

    // MARK: - Picture: 2 bits a pixel, most significant pixel first, 0 = white

    /// Bytes from the start of video memory to the end of the last pixel shown.
    public static func pictureBytes(rowPixels: Int, width: Int, height: Int) -> Int {
        (BoardFacts.shownPixels(rowPixels: rowPixels, width: width, height: height) + 3) / 4
    }

    /// Video memory as RGBA, alpha 255. Only the first `pictureBytes` of `video` are read;
    /// `rowPixels` is a multiple of 4.
    public static func rgba(video: [UInt8], rowPixels: Int, width: Int, height: Int) -> [UInt8] {
        precondition(video.count >= pictureBytes(rowPixels: rowPixels, width: width, height: height),
                     "video memory is smaller than the screen")
        let count = width * height
        return [UInt8](unsafeUninitializedCapacity: count * 4) { bytes, made in
            guard let out = bytes.baseAddress else { return }
            let pixels = UnsafeMutableRawPointer(out).bindMemory(to: UInt32.self, capacity: count)
            video.withUnsafeBufferPointer { source in
                guard let first = source.baseAddress else { return }
                for row in 0..<height {
                    grayRow(first, row * rowPixels, pixels + row * width, width)
                }
            }
            made = count * 4
        }
    }

    /// The four levels as RGBA pixels as they lie in memory (little-endian host).
    private static let grays: [UInt32] = (0..<4).map { level in
        let shade = UInt32(255 - level * 85)
        return 0xFF00_0000 | shade << 16 | shade << 8 | shade
    }

    private static let grayQuads: [SIMD4<UInt32>] = (0..<256).map { byte in
        SIMD4(grays[byte >> 6], grays[byte >> 4 & 3], grays[byte >> 2 & 3], grays[byte & 3])
    }

    /// `first` counts pixels from the start of video memory.
    private static func grayRow(_ video: UnsafePointer<UInt8>, _ first: Int, _ out: UnsafeMutablePointer<UInt32>, _ width: Int) {
        let source = video + first / 4
        grayQuads.withUnsafeBufferPointer { palette in
            for group in 0..<(width >> 2) {
                UnsafeMutableRawPointer(out + group * 4).storeBytes(of: palette[Int(source[group])], as: SIMD4<UInt32>.self)
            }
        }
        for x in (width & ~3)..<width {
            out[x] = grays[Int(source[x >> 2] >> UInt8(6 - (x & 3) * 2) & 3)]
        }
    }
}
