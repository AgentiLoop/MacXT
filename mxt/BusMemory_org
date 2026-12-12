import NeXTdimension
import Foundation

/// Address decoding, memory-write functions and video conversion for the CPU bus.
enum BusMemory {
    /// The window this emulator does not decode and the guest touches anyway:
    /// $0220_0000, which the ROM reads as a probe, and $0221_0000–3, which NeXTSTEP
    /// writes once the Workspace is up. Reads give zero and writes are dropped.
    ///
    /// Every 68040 board does it, not only the turbo ones — a NeXTcube, a cube with a
    /// NeXTdimension and a turbo cube all reach $0221_0000 with the same disk — so this
    /// follows the mirror, which is what tells a 68040 from the 68030 board.
    ///
    /// This is a stopgap, and deliberately a narrow one. Folding the window down to the
    /// device bank — as the 68040 boards' BMAP mirror at $0210_0000 is folded — was
    /// tried both for the whole window and for the four bytes alone, on the theory that
    /// they are `NEXT_P_BRIGHTNESS` reached with a BMAP base of $0020_0000. Both stop
    /// the kernel at 233M instructions with a translation fault, where leaving the
    /// accesses alone boots to the Workspace. Whatever is there, it is not the
    /// brightness register, and halting the machine over it helps nobody.
    static func undecodedDeviceWindow(_ address: UInt32, mirrorsDeviceSpace: Bool) -> Bool {
        mirrorsDeviceSpace && (0x0220_0000..<0x0222_0000).contains(address)
    }

    /// The device-bank address a mirrored access reaches; other addresses are unchanged.
    ///
    /// NetBSD's `next68k/include/cpu.h` writes the registers behind the BMAP chip as
    /// `NEXT_SLOT_ID_BMAP + $0200_6000` upwards — Ethernet, the DSP, the disk, SCSI, the
    /// floppy, the timer, the SCC, the event counter, the brightness at $0201_0000 and
    /// the memory timings — and gives that base as $0010_0000 on the 68040 boards. The
    /// registers that are not behind the BMAP, the DMA channels at $0200_00xx among
    /// them, keep their own addresses.
    ///
    /// Turbo boards touch $0220_0000 and $0221_0000–3, which this emulator does not
    /// decode. Folding them down to the device bank was tried twice — the whole window,
    /// and just the four bytes that look like `NEXT_P_BRIGHTNESS` with a BMAP base of
    /// $0020_0000 — and both stop the kernel at 233M instructions with a translation
    /// fault, where leaving them alone boots to the Workspace. So whatever lives there
    /// is not the brightness register, and `undecodedDeviceWindow` below swallows the
    /// accesses rather than guessing: a halt there stops a machine that otherwise runs.
    static func deviceAddress(_ address: UInt32, mirrorsDeviceSpace: Bool) -> UInt32 {
        if mirrorsDeviceSpace, (0x0210_0000..<0x0212_0000).contains(address) {
            return address - 0x0010_0000
        }

        return address
    }

    /// NextBus slot ($Fsxxxxxx) and board ($s0000000, s = 2–7) spaces: nil when
    /// `address` is outside them.
    static func nextBusRegister(at address: UInt32) -> Int?? {
        guard address >= 0xF000_0000 || (0x2000_0000..<0x8000_0000).contains(address) else { return nil }
        guard address >> 24 == 0xF0, address & 0x00FF_FFFF >= 0x00FF_FFE8 else { return .some(nil) }
        return .some(Int(address & 0x1F))
    }

    // Non-turbo monochrome MWF apertures. Decode only
    // the mapped VRAM span, not the holes between its four 16-MiB-spaced aliases.
    static func writeFunction(at address: UInt32, videoCount: Int, videoMask: UInt32) -> (target: UInt32, function: UInt32)? {
        if (0x1000_0000..<0x2000_0000).contains(address) {
            return (NeXTBus.ramBase | (address & 0x03FF_FFFF), (address >> 26) & 3)
        }
        if (0x0C00_0000..<0x1000_0000).contains(address), address & 0x00FF_FFFF < UInt32(videoCount) {
            return (NeXTBus.videoBase | (address & videoMask), (address >> 24) & 3)
        }
        return nil
    }

    // Arithmetic form of the MWF 4x4 pixel truth tables.
    // Each two-bit lane is combined separately; no carry crosses pixel boundaries.
    private static let writeFunctionNibbles: [UInt8] = (0..<1024).map { index in
        let function = index >> 8
        let old = UInt8((index >> 4) & 15), new = UInt8(index & 15)
        var result: UInt8 = 0
        for shift in stride(from: 0, to: 4, by: 2) {
            let a = (old >> shift) & 3
            let b = (new >> shift) & 3
            let pixel: UInt8
            switch function {
            case 0: pixel = (a * b + 1) / 3
            case 1: pixel = min(3, a + b)
            case 2: pixel = (a * (3 - b) + 1) / 3
            default: pixel = 3 - ((3 - a) * (3 - b) + 1) / 3
            }
            result |= pixel << shift
        }
        return result
    }

    static func combinedByte(old: UInt8, new: UInt8, function: UInt32) -> UInt8 {
        let base = Int(function) << 8
        return Self.writeFunctionNibbles[base | Int(old & 15) << 4 | Int(new & 15)]
            | Self.writeFunctionNibbles[base | Int(old >> 4) << 4 | Int(new >> 4)] << 4
    }

    /// True where this machine maps nothing, which is a bus error: a station has only its
    /// device bank outside memory, a turbo cube that and NextBus.
    static func absent(_ device: UInt32, color: Bool, turbo: Bool) -> Bool {
        guard color || turbo, !(0x0200_0000..<0x0202_0000).contains(device) else { return false }
        return color || nextBusRegister(at: device) == nil
    }

    /// The RGBA picture of a copy of video memory. Monochrome: four pixels per byte, most
    /// significant pixel first; zero is white. Color: one big-endian 16-bit word per
    /// pixel, four bits each of red, green and blue from the top and four unused bits.
    /// A row holds 1152 pixels, or just the 1120 shown on a turbo board, or the width of
    /// another screen size.
    static func rgba(video: [UInt8], color: Bool = false, turbo: Bool = false,
                     screen: ScreenSize = .standard) -> [UInt8] {
        let rowPixels = screen == .standard && !turbo ? NeXTBus.colorVideoStride : screen.width
        let videoWidth = screen.width, videoHeight = screen.height
        var pixels = [UInt8](repeating: 255, count: videoWidth * videoHeight * 4)
        pixels.withUnsafeMutableBufferPointer { output in
            video.withUnsafeBufferPointer { source in
                for y in 0..<videoHeight where color {
                    var offset = y * videoWidth * 4
                    var word = y * rowPixels * 2
                    for _ in 0..<videoWidth {
                        output[offset] = (source[word] >> 4) * 17
                        output[offset + 1] = (source[word] & 0x0F) * 17
                        output[offset + 2] = (source[word + 1] >> 4) * 17
                        offset += 4
                        word += 2
                    }
                }
                for y in 0..<videoHeight where !color {
                    var offset = y * videoWidth * 4
                    for column in 0..<videoWidth / 4 {
                        let packed = source[y * rowPixels / 4 + column]
                        for pixel in 0..<4 {
                            let shade = 255 - ((packed >> UInt8(6 - pixel * 2)) & 3) * 85
                            output[offset] = shade
                            output[offset + 1] = shade
                            output[offset + 2] = shade
                            offset += 4
                        }
                    }
                }
            }
        }
        return pixels
    }
}
