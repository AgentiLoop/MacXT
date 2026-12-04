import Foundation

// A guest screen bigger than NeXT's own 1120 by 832, such as 1920 by 1080: everything
// the emulated machine does for it is in this file, except for the two register reads
// that start it. (The window's sizes are in MetalDisplay.swift.)
//
// 1. The size itself. NeXTSTEP 3.3 takes a turbo board's screen size from the display
//    counts of the turbo memory controller, the low 12 bits of the timing registers
//    $02200088 (width in units of four pixels) and $0220008C (height). `TMC.screen`
//    answers there (TMC.swift). The non-turbo boards have no such registers: their
//    kernel has 1120 by 832 built in.
// 2. The ROM describes the display itself, with built-in sizes. `describingScreen`
//    changes that in the machine's copy of the ROM and brings its checksum up to date.
// 3. Video memory has to hold the bigger picture: `videoMemoryBytes`.
// 4. The kernel has the extent of video memory built in. `extendKernelVideoMemory`
//    gives the two instructions the real extent while the kernel is being loaded.

/// The guest screen in pixels. The boards' own is 1120 by 832. Any other size is something
/// no NeXT had, and only the turbo boards can be given one: NeXTSTEP reads their screen
/// size from the display counts of the turbo memory controller (`TMC.screen`). The ROM's
/// own description of the display is changed in the machine's copy of the ROM
/// (`NeXTBus.describingScreen`), video memory grows to hold the picture, and the kernel
/// is told of that as it is loaded (`NeXTBus.extendKernelVideoMemory`).
struct ScreenSize: Hashable, Codable, Sendable {
    let width: Int
    let height: Int
    static let standard = ScreenSize(width: 1120, height: 832)
    static let hd = ScreenSize(width: 1920, height: 1080)
    /// The sizes on offer, in the order of Machine > Screen Size.
    static let all = [standard, hd]

    /// As the menu names it: "1920 × 1080".
    var name: String { "\(width) × \(height)" }
    /// As `--screen` names it: "1920x1080".
    var option: String { "\(width)x\(height)" }
}

extension MachineType {
    /// Whether this machine can be given a screen of that size: the boards' own, or on a
    /// turbo board any.
    func takes(_ size: ScreenSize) -> Bool { size == .standard || isTurbo }
}

extension NeXTBus {
    private static func rowBytes(_ screen: ScreenSize, color: Bool) -> Int { color ? screen.width * 2 : screen.width / 4 }
    // Rows of video memory the ROM describes after the picture: to line 910, or 936 on turbo boards.
    private static func spareRows(turbo: Bool) -> Int { turbo ? 104 : 78 }

    /// Bytes of video memory a machine with that screen has: the picture and the rows
    /// the ROM keeps after it, in a power of two.
    static func videoMemoryBytes(_ screen: ScreenSize, color: Bool, turbo: Bool) -> Int {
        let needed = rowBytes(screen, color: color) * (screen.height + spareRows(turbo: turbo))
        return 1 << (Int.bitWidth - (needed - 1).leadingZeroBitCount)
    }

    /// A copy of `rom` whose description of the display is `screen`.
    ///
    /// The ROM fills in the display's description (`km_coninfo` in its globals, 804 bytes
    /// in) in one function for each pixel format: pixels per 32-bit word, bytes per row,
    /// width, row width, height, and where the picture and the rows after it are. Each
    /// such function for the 1120-pixel display ends by copying two bytes and returning.
    /// That end is moved to unused ROM space, behind instructions that store the new
    /// sizes, and replaced by a jump there, and the ROM's checksum is brought up to date.
    /// Found by their instructions, so it holds for the Rev 2.5 v66 and Rev 3.3 v74 ROMs
    /// alike; a ROM without them is refused.
    static func describingScreen(_ screen: ScreenSize, rom image: [UInt8], turbo: Bool) throws -> [UInt8] {
        func bytes(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) } }
        var rom = image
        var free = 0x1_F000
        let widthStore: [UInt8] = [0x21, 0x7C, 0x00, 0x00, 0x04, 0x60, 0x03, 0x2C] // MOVE.L #1120,812(A0)
        let ending: [UInt8] = [0x11, 0x68, 0x00, 0x09, 0x03, 0x4C]                 // MOVE.B 9(A0),844(A0)
        for start in stride(from: 0, to: image.count - 6, by: 2) {
            // MOVEQ #2 (16-bit color) or #16 (2-bit grey),Dn; MOVE.L Dn,804(A0)
            let pixelsPerWord = Int(image[start + 1])
            guard image[start] & 0xF1 == 0x70, pixelsPerWord == 2 || pixelsPerWord == 16,
                  image[start + 2] == 0x21, image[start + 3] == 0x40 | (image[start] >> 1) & 7,
                  image[start + 4] == 0x03, image[start + 5] == 0x24 else { continue }
            guard let end = stride(from: start, to: min(start + 0x300, image.count - 2), by: 2)
                .first(where: { image[$0] == 0x4E && image[$0 + 1] == 0x75 }) else { continue }
            let body = Array(image[start..<end])
            func offset(of pattern: [UInt8]) -> Int? {
                stride(from: 0, through: body.count - pattern.count, by: 2).first { Array(body[$0..<$0 + pattern.count]) == pattern }
            }
            guard offset(of: widthStore) != nil, let hook = offset(of: ending).map({ start + $0 }) else { continue }
            let row = pixelsPerWord == 2 ? screen.width * 2 : screen.width / 4
            let base = turbo ? 0x0C00_0000 : pixelsPerWord == 2 ? 0x2C00_0000 : Int(videoBase)
            let shown = row * screen.height
            var code: [UInt8] = []
            for (field, value) in [(808, row), (812, screen.width), (816, screen.width), (820, screen.height),
                                   (876, shown), (880, base + shown), (884, base + shown),
                                   (888, row * spareRows(turbo: turbo))] {
                code += [0x21, 0x7C] + bytes(value) + [UInt8(field >> 8), UInt8(field & 0xFF)] // MOVE.L #value,field(A0)
            }
            code += image[hook..<end + 2]
            guard free + code.count <= rom.count, rom[free..<free + code.count].allSatisfy({ $0 == 0 }) else {
                throw MachineError.screenUnsupported
            }
            rom.replaceSubrange(free..<free + code.count, with: code)
            rom.replaceSubrange(hook..<hook + 6, with: [0x4E, 0xF9] + bytes(0x0100_0000 + free)) // JMP
            free += code.count
        }
        guard free > 0x1_F000 else { throw MachineError.screenUnsupported }
        // The ROM's first test compares the CRC-32 of everything after its 30-byte
        // header with the long at 26 (Rev 3.3 v74, $010003CC and $0100418E).
        func checksum(_ rom: [UInt8]) -> [UInt8] {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in rom[30...] {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = crc & 1 != 0 ? crc >> 1 ^ 0xEDB8_8320 : crc >> 1 }
            }
            return bytes(Int(~crc))
        }
        if Array(image[26..<30]) == checksum(image) { rom.replaceSubrange(26..<30, with: checksum(rom)) }
        return rom
    }

    /// NeXTSTEP 3.3's kernel has the extent of a turbo board's video memory built in: 2 MiB
    /// on a color board, 936 rows on a monochrome one. It describes what is left after the
    /// picture as the rows behind it, and with a bigger screen that is less than nothing,
    /// which the kernel does not survive (it halted on a fault while starting). This looks
    /// for those two instructions in the first 2 MiB of RAM, where the kernel is loaded
    /// (mk-171.9: $04097FC6 and $040976FC), and gives them this machine's extent.
    /// `NeXTMachine` calls it regularly while a kernel may be loading.
    mutating func extendKernelVideoMemory() {
        let instructions: [(pattern: [UInt8], value: Int)] = [
            // MOVE.L #$200000,D5; SUB.L 72(A1),D5
            ([0x2A, 0x3C, 0x00, 0x20, 0x00, 0x00, 0x9A, 0xA9, 0x00, 0x48], video.count),
            // MOVE.L #936,D0; CMPI.W #313,...
            ([0x20, 0x3C, 0x00, 0x00, 0x03, 0xA8, 0x0C, 0x79, 0x01, 0x39], screen.height + Self.spareRows(turbo: true)),
        ]
        for (pattern, value) in instructions {
            let found: Int? = ram.withUnsafeBytes { ram in
                memmem(ram.baseAddress, min(ram.count, 2 << 20), pattern, pattern.count)
                    .map { ram.baseAddress!.distance(to: UnsafeRawPointer($0)) }
            }
            guard let found else { continue }
            for index in 0..<4 { ram[found + 2 + index] = UInt8(truncatingIfNeeded: value >> (24 - index * 8)) }
        }
    }
}
