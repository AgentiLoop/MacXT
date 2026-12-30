// Historical source credit: Previous NeXT Emulator and its contributors.
// MacXT 4f9cee8 Sources/MacXT/NeXTBus.swift:417-434 has the same four pixel
// truth tables, in the same order, as Previous r1901 src/cpu/memory.c:560-586;
// its alias-read rule (:456) matches memory.c:632-651. MacXT c18e218 removed
// that read rule and b91ad85 changed the function ordering and product rounding.
// This credits the earlier implementation, not the replacement rules below.
// memory.c credits Bernd Schmidt (UAE), Thomas Huth (Hatari adaptation) and
// Andreas Grabher (Previous adaptation), not separately the pixel routines.
// Previous's source notice is GPL-2.0-or-later; see this package's NOTICE.md.
//
// Stateless bus helpers: undecoded window, BMAP mirror fold, absent device space,
// memory-write functions and the way to the boards' video-to-RGBA conversions, written from
// CLEANROOM_SPEC.md (3.2.2, 3.2.7) only.
// Manual: none held for the NeXT boards. Device addresses are those of NetBSD
//   sys/arch/next68k/include/cpu.h; the mirror fold and the absent ranges are [compat] (what
//   NeXT's ROMs and systems read back). The memory-write functions: which is at which address
//   is the same header's (NeXT's names P_WF4VIDEO ... P_WF1MEM, lines 163-171); what each
//   leaves in a pixel is NeXT's own software form of it in NEXTSTEP 3.3's WindowServer
//   (CLEANROOM_SPEC.md 6.9).

import GuestScreen
import NeXTInterfaceChip
import NeXTcube
import NeXTstation

/// Address arithmetic and picture conversion the bus uses, free of any bus state.
enum BusMemory {
    // MARK: Board device space

    private static let mirroredDevices: ClosedRange<UInt32> = 0x0210_0000...0x0211_FFFF
    private static let undecoded: ClosedRange<UInt32> = 0x0220_0000...0x0221_FFFF
    private static let neverAbsent: ClosedRange<UInt32> = 0x0200_0000...0x0201_FFFF

    /// The window 68040 boards leave undecoded: reads give 0, writes vanish.
    @inline(__always)
    static func undecodedDeviceWindow(_ address: UInt32, mirrorsDeviceSpace: Bool) -> Bool {
        mirrorsDeviceSpace && undecoded.contains(address)
    }

    /// Folds the BMAP mirror of the device space onto the device space itself.
    @inline(__always)
    static func deviceAddress(_ address: UInt32, mirrorsDeviceSpace: Bool) -> UInt32 {
        mirrorsDeviceSpace && mirroredDevices.contains(address) ? address &- 0x0010_0000 : address
    }

    // MARK: NextBus (which addresses are the NextBus's is NeXTInterfaceChip's `isNextBus`)

    /// Whether nothing answers at a device address (bus error) on this board. Beyond the
    /// device registers every board has: a board without NextBus slots has nothing; a board
    /// with slots but without the interface chip in board space has only NextBus space.
    @inline(__always)
    static func absent(_ device: UInt32, slots: Bool, chipInBoardSpace: Bool) -> Bool {
        guard !(slots && chipInBoardSpace), !neverAbsent.contains(device) else { return false }
        return !slots || !InterfaceChip.isNextBus(device)
    }

    // MARK: Memory write functions (non-turbo monochrome boards)

    /// The memory an alias writes through to, and the function it combines with: its place in
    /// the order of the addresses, 0 to 3 (`levelLeftInMemory`).
    struct Alias {
        let target: UInt32
        let function: UInt32
    }

    @inline(__always)
    static func writeFunction(at address: UInt32, videoCount: Int, videoMask: UInt32) -> Alias? {
        switch address >> 28 {
        case 0x1:
            return Alias(target: 0x0400_0000 | address & 0x03FF_FFFF, function: address >> 26 & 3)
        case 0x0 where address >= 0x0C00_0000 && Int(address & 0x00FF_FFFF) < videoCount:
            return Alias(target: 0x0B00_0000 | address & videoMask, function: address >> 24 & 3)
        default:
            return nil
        }
    }

    /// The level (0 white to 3 black) a pixel is left at when `written` comes through a
    /// memory-write function to a pixel that held `held`. `placeInAddressOrder` is 0 for
    /// $0C000000 and $10000000 and 3 for $0F000000 and $1C000000.
    ///
    /// Which function is where: NeXT's names for the eight addresses, in NetBSD's cpu.h. A is
    /// what is written, B what memory holds, each a level over 3.
    /// What each leaves: the routines of NeXT's WindowServer (NEXTSTEP 3.3) that do the same
    /// four in software, run over all sixteen pairs of levels. Its numbers are its own: its
    /// `_WF1ConLine` is the header's "ceil(A+B)".
    private static func levelLeftInMemory(placeInAddressOrder: Int, held: Int, written: Int) -> Int {
        switch placeInAddressOrder {
        // P_WF4VIDEO, P_WF4MEM "A+B-AB" (`_WF3ConLine`): the product to the nearest level.
        case 0: 3 - ((3 - held) * (3 - written) + 1) / 3
        // P_WF3VIDEO, P_WF3MEM "(1-A)B" (`_WF2ConLine`): to the nearest level.
        case 1: (held * (3 - written) + 1) / 3
        // P_WF2VIDEO, P_WF2MEM "ceil(A+B)" (`_WF1ConLine`): the sum, black at most.
        case 2: min(3, held + written)
        // P_WF1VIDEO, P_WF1MEM "AB" (`_WF4ConLine`): the product cut down to a whole level,
        // which for these levels is max(0, A + B - 3).
        default: held * written / 3
        }
    }

    /// Per function, 256 entries combine two adjacent pixels at once.
    private static let pixelTable: [UInt8] = (0..<1024).map { i in
        let function = i >> 8, old = i >> 4 & 15, new = i & 15
        return UInt8(levelLeftInMemory(placeInAddressOrder: function, held: old >> 2, written: new >> 2) << 2
                     | levelLeftInMemory(placeInAddressOrder: function, held: old & 3, written: new & 3))
    }

    static func combinedByte(old: UInt8, new: UInt8, function: UInt32) -> UInt8 {
        let base = Int(function & 3) << 8
        let low = base | Int(old & 15) << 4 | Int(new & 15)
        let high = base | Int(old >> 4) << 4 | Int(new >> 4)
        return pixelTable[low] | pixelTable[high] << 4
    }

    /// The same for `width` bytes, each combined on its own.
    static func combined(old: UInt32, new: UInt32, width: Int, function: UInt32) -> UInt32 {
        var result: UInt32 = 0
        for shift in stride(from: UInt32(width - 1) * 8, through: 0, by: -8) {
            result = result << 8 | UInt32(combinedByte(old: UInt8(truncatingIfNeeded: old >> shift),
                                                       new: UInt8(truncatingIfNeeded: new >> shift), function: function))
        }
        return result
    }

    // MARK: Picture (the formats are the boards': NeXTcube's `CubeBoard`, NeXTstation's `StationBoard`)

    /// Pixels from the start of one row of video memory to the start of the next.
    static func rowPixels(color: Bool, turbo: Bool, screen: ScreenSize) -> Int {
        screen == .standard ? MachineType(color: color, turbo: turbo).facts.standardRowPixels : screen.width
    }

    /// Bytes from the start of video memory to the end of the last pixel on the screen.
    static func pictureBytes(color: Bool, turbo: Bool, screen: ScreenSize) -> Int {
        let pitch = rowPixels(color: color, turbo: turbo, screen: screen)
        return color
            ? StationBoard.pictureBytes(rowPixels: pitch, width: screen.width, height: screen.height)
            : CubeBoard.pictureBytes(rowPixels: pitch, width: screen.width, height: screen.height)
    }

    /// Video memory as RGBA, alpha 255. Colour: 12-bit RGB in big-endian 16-bit pixels.
    /// Monochrome: 2-bit levels, most significant pixel first, 0 = white. Only the first
    /// `pictureBytes` of `video` are read.
    static func rgba(video: [UInt8], color: Bool = false, turbo: Bool = false,
                     screen: ScreenSize = .standard) -> [UInt8] {
        let pitch = rowPixels(color: color, turbo: turbo, screen: screen)
        return color
            ? StationBoard.rgba(video: video, rowPixels: pitch, width: screen.width, height: screen.height)
            : CubeBoard.rgba(video: video, rowPixels: pitch, width: screen.width, height: screen.height)
    }
}
