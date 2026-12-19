// The NeXTstation Color and NeXTstation Turbo Color CPU boards (68040, 12-bit colour): the
// facts a machine reads when it is made, where their colour registers answer, and the
// picture their video memory holds. Written from this module's CLEANROOM_SPEC.md (Part 3).
// Manual: none held: the project holds no NeXT hardware manual for these boards, and nothing
//   here has been checked against one. The RAMDAC the colour registers reach is Brooktree's
//   Bt463 (no data sheet is held; the Bt463RAMDAC module of MacXTChips rests on NetBSD's bt463reg.h
//   and the guests' logged accesses). Every value and
//   address here is what the NeXT ROMs (Rev 2.5 v66 for the Color, Rev 3.3 v74 for the Turbo
//   Color), NeXTSTEP 3.3 and OPENSTEP 4.2 read back or rely on, set down in CLEANROOM_SPEC.md
//   3.1-3.4 and marked [compat] there. Exceptions: the system control registers' fields are
//   named by the ROMs' own monitor and their values measured (CLEANROOM_SPEC.md 3.5); the
//   NeXTstation Color's register addresses are NetBSD's (next68k cpu.h, NEXT_P_C16_...).

import NeXTBoardFacts

/// The colour station's two 68040 boards.
public enum StationBoard {
    private static let megabyte = 1 << 20

    private static let colorBoard = BoardFacts(
        boardName: "NeXTstation Color", color: true, turbo: false, boardMHz: 25,
        mainMemoryBytes: 32 * megabyte, memoryCode: 0xF249, videoMemoryBytes: 2 * megabyte,
        videoAddress: 0x2C00_0000, videoWindowBytes: 0x0100_0000, standardRowPixels: 1152, blendsWrites: false,
        hasNextBusSlots: false, chipInBoardSpace: false,
        // CPUrev's upper digit 3: the colour station. ccms 2: 25 MHz.
        systemControl1: 0x0000_3002, scr2Reset: 0, kmsRevision: 0, retraceSource: .colorVideo)

    private static let turboColorBoard = BoardFacts(
        boardName: "NeXTstation Turbo Color", color: true, turbo: true, boardMHz: 33,
        mainMemoryBytes: 128 * megabyte, memoryCode: 0x0249, videoMemoryBytes: 2 * megabyte,
        videoAddress: 0x0C00_0000, videoWindowBytes: 0x0100_0000, standardRowPixels: 1120, blendsWrites: false,
        hasNextBusSlots: false, chipInBoardSpace: false,
        // SCR2 bit 12 is the ROM's "vmode"; this board's ROM and kernels need it set.
        systemControl1: 0x0000_4000, scr2Reset: 0x0000_1000, kmsRevision: 1, retraceSource: .memoryController)

    public static func facts(turbo: Bool) -> BoardFacts { turbo ? turboColorBoard : colorBoard }

    // MARK: - Colour registers

    /// A register of the colour video hardware.
    public enum ColorRegister: Equatable, Sendable {
        /// One of the Bt463's four registers.
        case dac(UInt32)
        /// One of the three video bytes: 0 the video command, 1 the memory controller's DRAM
        /// timing byte, 2 its VRAM timing byte.
        case videoByte(Int)
    }

    /// The colour register a device address selects on this kind of board, if any.
    @inlinable public static func colorRegister(at address: UInt32, turbo: Bool) -> ColorRegister? {
        switch address {
        case 0x0201_C000...0x0201_C003 where turbo: return .dac(address & 3)
        case 0x0201_8100...0x0201_8103 where !turbo: return .dac(address & 3)
        case 0x0201_8180 where !turbo: return .videoByte(0)
        case 0x0201_8190 where !turbo: return .videoByte(1)
        case 0x0201_8198 where !turbo: return .videoByte(2)
        default: return nil
        }
    }

    // MARK: - Picture: 16 bits a pixel, big-endian, RRRRGGGG BBBBxxxx

    /// Bytes from the start of video memory to the end of the last pixel shown.
    public static func pictureBytes(rowPixels: Int, width: Int, height: Int) -> Int {
        BoardFacts.shownPixels(rowPixels: rowPixels, width: width, height: height) * 2
    }

    /// Video memory as RGBA, alpha 255. Only the first `pictureBytes` of `video` are read.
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
                    colorRow(first, row * rowPixels, pixels + row * width, width)
                }
            }
            made = count * 4
        }
    }

    /// `first` counts pixels from the start of video memory. Each 4-bit level times 17.
    private static func colorRow(_ video: UnsafePointer<UInt8>, _ first: Int, _ out: UnsafeMutablePointer<UInt32>, _ width: Int) {
        var source = video + first * 2
        for x in 0..<width {
            let high = UInt32(source[0]), low = UInt32(source[1])
            // One RGBA pixel as it lies in memory (little-endian host).
            out[x] = 0xFF00_0000 | (low >> 4) * 17 << 16 | (high & 15) * 17 << 8 | (high >> 4) * 17
            source += 2
        }
    }
}
