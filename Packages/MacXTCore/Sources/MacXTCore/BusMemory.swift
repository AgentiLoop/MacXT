// Clean-room stateless bus helpers: undecoded window, BMAP mirror fold, NextBus slot decode,
// memory-write functions and video-to-RGBA conversion, written from CLEANROOM_SPEC.md (3.2.2) only.

import NeXTdimension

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

    // MARK: NextBus

    /// nil: not NextBus space. `.some(nil)`: NextBus space without a register (bus error).
    /// `.some(r)`: slot register r.
    @inline(__always)
    static func nextBusRegister(at address: UInt32) -> Int?? {
        let slotSpace = address >= 0xF000_0000 || (0x2000_0000...0x7FFF_FFFF).contains(address)
        guard slotSpace else { return nil }
        let isRegister = address >> 24 == 0xF0 && address & 0x00FF_FFFF >= 0x00FF_FFE8
        return .some(isRegister ? Int(address & 0x1F) : nil)
    }

    /// Whether nothing answers at a device address (bus error) on this board.
    @inline(__always)
    static func absent(_ device: UInt32, color: Bool, turbo: Bool) -> Bool {
        guard color || turbo, !neverAbsent.contains(device) else { return false }
        return color || nextBusRegister(at: device) == nil
    }

    // MARK: Memory write functions (non-turbo monochrome boards)

    /// The memory an alias writes through to, and the function it combines with.
    @inline(__always)
    static func writeFunction(at address: UInt32, videoCount: Int, videoMask: UInt32)
        -> (target: UInt32, function: UInt32)? {
        switch address >> 28 {
        case 0x1:
            return (0x0400_0000 | address & 0x03FF_FFFF, address >> 26 & 3)
        case 0x0 where address >= 0x0C00_0000 && Int(address & 0x00FF_FFFF) < videoCount:
            return (0x0B00_0000 | address & videoMask, address >> 24 & 3)
        default:
            return nil
        }
    }

    /// One pixel level (0–3) combined from old `a` and written `b`, per function.
    private static func combine(_ function: Int, _ a: Int, _ b: Int) -> Int {
        switch function {
        case 0: (a * b + 1) / 3
        case 1: min(3, a + b)
        case 2: (a * (3 - b) + 1) / 3
        default: 3 - ((3 - a) * (3 - b) + 1) / 3
        }
    }

    /// Per function, 256 entries combine two adjacent pixels at once.
    private static let pixelTable: [UInt8] = (0..<1024).map { i in
        let function = i >> 8, old = i >> 4 & 15, new = i & 15
        return UInt8(combine(function, old >> 2, new >> 2) << 2
                     | combine(function, old & 3, new & 3))
    }

    static func combinedByte(old: UInt8, new: UInt8, function: UInt32) -> UInt8 {
        let base = Int(function & 3) << 8
        let low = base | Int(old & 15) << 4 | Int(new & 15)
        let high = base | Int(old >> 4) << 4 | Int(new >> 4)
        return pixelTable[low] | pixelTable[high] << 4
    }

    // MARK: Picture

    /// Pixels from the start of one row of video memory to the start of the next.
    static func rowPixels(turbo: Bool, screen: ScreenSize) -> Int {
        screen == .standard && !turbo ? NeXTBus.colorVideoStride : screen.width
    }

    /// Bytes from the start of video memory to the end of the last pixel on the screen.
    static func pictureBytes(color: Bool, turbo: Bool, screen: ScreenSize) -> Int {
        let width = screen.width, height = screen.height
        let pitch = rowPixels(turbo: turbo, screen: screen)
        let last = height > 0 ? (height - 1) * pitch + width : 0
        return color ? last * 2 : (last + 3) / 4
    }

    /// Video memory as RGBA, alpha 255. Colour: 12-bit RGB in big-endian 16-bit pixels.
    /// Monochrome: 2-bit levels, most significant pixel first, 0 = white. Only the first
    /// `pictureBytes` of `video` are read.
    static func rgba(video: [UInt8], color: Bool = false, turbo: Bool = false,
                     screen: ScreenSize = .standard) -> [UInt8] {
        let width = screen.width, height = screen.height
        let pitch = rowPixels(turbo: turbo, screen: screen)
        precondition(video.count >= pictureBytes(color: color, turbo: turbo, screen: screen),
                     "video memory is smaller than the screen")
        let count = width * height
        return [UInt8](unsafeUninitializedCapacity: count * 4) { bytes, made in
            guard let out = bytes.baseAddress else { return }
            let pixels = UnsafeMutableRawPointer(out).bindMemory(to: UInt32.self, capacity: count)
            video.withUnsafeBufferPointer { source in
                guard let first = source.baseAddress else { return }
                let plot = color ? colorRow : grayRow
                for row in 0..<height {
                    plot(first, row * pitch, pixels + row * width, width)
                }
            }
            made = count * 4
        }
    }

    /// One RGBA pixel as it lies in memory (little-endian host).
    @inline(__always)
    private static func opaque(_ red: UInt32, _ green: UInt32, _ blue: UInt32) -> UInt32 {
        0xFF00_0000 | blue << 16 | green << 8 | red
    }

    private static let grays: [UInt32] = (0..<4).map { level in
        let shade = UInt32(255 - level * 85)
        return opaque(shade, shade, shade)
    }

    /// `first` counts pixels from the start of video memory.
    private static func colorRow(_ video: UnsafePointer<UInt8>, _ first: Int, _ out: UnsafeMutablePointer<UInt32>, _ width: Int) {
        var source = video + first * 2
        for x in 0..<width {
            let high = UInt32(source[0]), low = UInt32(source[1])
            out[x] = opaque((high >> 4) * 17, (high & 15) * 17, (low >> 4) * 17)
            source += 2
        }
    }

    private static func grayRow(_ video: UnsafePointer<UInt8>, _ first: Int, _ out: UnsafeMutablePointer<UInt32>, _ width: Int) {
        let source = video + first / 4
        grays.withUnsafeBufferPointer { palette in
            // Four pixels of one byte are written together; a whole byte holds four whole pixels.
            var x = 0
            for _ in 0..<(width >> 2) {
                let byte = source[x >> 2]
                out[x] = palette[Int(byte >> 6 & 3)]
                out[x + 1] = palette[Int(byte >> 4 & 3)]
                out[x + 2] = palette[Int(byte >> 2 & 3)]
                out[x + 3] = palette[Int(byte & 3)]
                x += 4
            }
            for _ in 0..<(width & 3) {
                let byte = source[x >> 2]
                out[x] = palette[Int(byte >> UInt8(6 - (x & 3) * 2) & 3)]
                x += 1
            }
        }
    }
}

