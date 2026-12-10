import Foundation

// A guest screen bigger than NeXT's own 1120 by 832, such as 1920 by 1080: everything
// the emulated machine does for it is in this file, except for the two register reads
// that start it. (The window's sizes are in MetalDisplay.swift.)
//
// 1. The size itself. NeXTSTEP 3.3 takes a turbo board's screen size from the display
//    counts of the turbo memory controller, the low 12 bits of the timing registers
//    $02200088 (width in units of four pixels) and $0220008C (height), and so does
//    OPENSTEP 4.2. `TMC.screen` answers there (TMC.swift). The non-turbo boards have no such registers: their
//    kernel has 1120 by 832 built in, in the instructions that describe the screen.
//    `extendKernelVideoMemory` changes those while the kernel is being loaded.
// 2. The ROM describes the display itself, with built-in sizes. `describingScreen`
//    changes that in the machine's copy of the ROM and brings its checksum up to date.
// 3. Video memory has to hold the bigger picture: `videoMemoryBytes`.
// 4. The kernel has the extent of video memory built in. `extendKernelVideoMemory`
//    gives the two instructions the real extent while the kernel is being loaded, and
//    the two functions that draw the pointer on a monochrome board the length of a row.
// 5. On a monochrome board the ROM starts out of the top of 256 KiB of video
//    memory, which a bigger picture covers. `movingEarlyGlobals` moves that to the top
//    of the bigger video memory.
//
// A NeXTdimension board's screen can be bigger too, in any NeXTcube (at the end of this
// file):
//
// 6. The size. The Window Server's driver for the board registers the screen with 1120
//    and 832 built in, and the board's i860 is sent the size from there.
//    `DimensionBoard.describingScreen(_:inDriver:)` puts the size into the driver as it
//    is read from the disk (`SCSITarget.dimensionScreen`).
// 7. Video memory: 8 MiB instead of 4 for 1920 by 1080, in rows of the screen's width
//    (`videoMemoryBytes`, `rowPixels`), and all four banks of main memory (`banks`).
// 8. The i860's kernel has the extent of video memory and the length of a row built
//    in. `describeScreenToKernel` changes those five instructions in the board's
//    memory when the i860 starts the kernel (`Dimension.run`).

/// The guest screen in pixels. The boards' own is 1120 by 832. Any other size is something
/// no NeXT had. The 68040 boards can be given one: NeXTSTEP reads a turbo board's screen
/// size from the display counts of the turbo memory controller (`TMC.screen`), and has
/// a non-turbo board's built into its kernel, where it is changed. The ROM's own
/// description of the display is changed in the machine's copy of the ROM
/// (`NeXTBus.describingScreen`), video memory grows to hold the picture, and the kernel
/// is told of that as it is loaded (`NeXTBus.extendKernelVideoMemory`). A NeXTdimension
/// board can be given one too (`DimensionBoard.screen`).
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

extension NeXTBus {
    private static func rowBytes(_ screen: ScreenSize, color: Bool) -> Int { color ? screen.width * 2 : screen.width / 4 }
    // Rows of video memory the ROM describes after the picture: to line 910, or 936 on turbo boards.
    private static func spareRows(turbo: Bool) -> Int { turbo ? 104 : 78 }

    // What a ROM keeps at the top of a monochrome board's video memory while it starts
    // (`movingEarlyGlobals`): its globals and exception vectors, 2 KiB, and before them
    // its stack; the Rev 2.5 ROM's first messages are 22 KiB below the top.
    private static func earlyGlobalsBytes(turbo: Bool) -> Int { turbo ? 0x800 : 0x5800 }

    /// Bytes of video memory a machine with that screen has: the picture and the rows
    /// the ROM keeps after it, and on a monochrome board what the ROM keeps at the top,
    /// in a power of two.
    static func videoMemoryBytes(_ screen: ScreenSize, color: Bool, turbo: Bool) -> Int {
        let needed = rowBytes(screen, color: color) * (screen.height + spareRows(turbo: turbo))
            + (color ? 0 : earlyGlobalsBytes(turbo: turbo))
        return 1 << (Int.bitWidth - (needed - 1).leadingZeroBitCount)
    }

    /// A copy of `rom` whose description of the display is `screen`.
    ///
    /// The ROM fills in the display's description (804 bytes into its globals) in one
    /// function for each pixel format: pixels per 32-bit word, bytes per row,
    /// width, row width, height, and where the picture and the rows after it are. Each
    /// such function for the 1120-pixel display ends by copying two bytes and returning.
    /// That end is moved to unused ROM space, behind instructions that store the new
    /// sizes, and replaced by a jump there, and the ROM's checksum is brought up to date.
    /// Found by their instructions, so it holds for the Rev 2.5 v66 and Rev 3.3 v74 ROMs
    /// alike; a ROM without them is refused. For a monochrome turbo board (`color`
    /// false) the ROM's early globals are moved as well (`movingEarlyGlobals`).
    static func describingScreen(_ screen: ScreenSize, rom image: [UInt8], turbo: Bool, color: Bool = false) throws -> [UInt8] {
        func bytes(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) } }
        var rom = image
        if !color {
            rom = movingEarlyGlobals(in: rom, to: videoMemoryBytes(screen, color: false, turbo: turbo))
        }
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

    /// A copy of `rom` that keeps its early globals at the top of `videoBytes` of video
    /// memory instead of the top of 256 KiB.
    ///
    /// Until it has sized main memory, the ROM of a monochrome board works out of video
    /// memory: its stack ends and its globals begin $3F800 bytes in, with the exception
    /// vectors $400 after that. That is behind the 832 rows of NeXT's own picture but
    /// inside a bigger one: the ROM then erased its own stack when it cleared the
    /// screen. The color boards start in main memory instead. Each address in these
    /// instructions is moved up by what video memory has grown:
    ///
    /// - Rev 3.3 v74 (turbo): `ADDA.L #$3F800,SP` at $010004D0; the buffer for its first
    ///   messages, `ADDI.L #$3FE00,D4` at $01001020 and $01001170, and that buffer's end,
    ///   `ADDI.L #$40000,D0; MOVE.L D0,232(A3)` at $01001052 and $010011A6.
    /// - Rev 2.5 v66: `LEA ($0B03F800,A5),SP` at $01000216; the buffer, `MOVE.L
    ///   #$0B03A800,D5; TST.L 16(A6)` at $01000CFC, and its end, `MOVE.L
    ///   #$0B03AC00,232(A3)` and `...,236(A3)` at $01000D16 and $01000D1E.
    ///
    /// Found by those instructions; in a ROM without them nothing is changed.
    static func movingEarlyGlobals(in image: [UInt8], to videoBytes: Int) -> [UInt8] {
        let instructions: [(pattern: [UInt8], at: Int)] = [
            ([0xDF, 0xFC, 0x00, 0x03, 0xF8, 0x00], 2),
            ([0x06, 0x84, 0x00, 0x03, 0xFE, 0x00], 2),
            ([0x06, 0x80, 0x00, 0x04, 0x00, 0x00, 0x27, 0x40, 0x00, 0xE8], 2),
            ([0x4F, 0xF5, 0x01, 0x70, 0x0B, 0x03, 0xF8, 0x00], 4),
            ([0x2A, 0x3C, 0x0B, 0x03, 0xA8, 0x00, 0x4A, 0xAE, 0x00, 0x10], 2),
            ([0x27, 0x7C, 0x0B, 0x03, 0xAC, 0x00, 0x00, 0xE8], 2),
            ([0x27, 0x7C, 0x0B, 0x03, 0xAC, 0x00, 0x00, 0xEC], 2),
        ]
        var rom = image
        for (pattern, at) in instructions {
            for start in stride(from: 0, through: image.count - pattern.count, by: 2)
            where image[start..<start + pattern.count].elementsEqual(pattern) {
                let value = image[start + at..<start + at + 4].reduce(0) { $0 << 8 | Int($1) } + videoBytes - 0x4_0000
                rom.replaceSubrange(start + at..<start + at + 4, with: longBytes(value))
            }
        }
        return rom
    }

    /// NeXTSTEP 3.3's kernel has the extent of a turbo board's video memory built in: 2 MiB
    /// on a color board, 936 rows on a monochrome one. It describes what is left after the
    /// picture as the rows behind it, and with a bigger screen that is less than nothing,
    /// which the kernel does not survive (it halted on a fault while starting). This looks
    /// for those two instructions in the first 2 MiB of RAM, where the kernel is loaded
    /// (mk-171.9: $04097FC6 and $040976FC), and gives them this machine's extent.
    ///
    /// The kernel draws the pointer on a monochrome board itself, and the two functions
    /// that put it on the screen and take it off have the longs in a row built in: 70 on
    /// a turbo board (`MOVEQ #70,D5; MOVE.L D5,-8(A6)` after a `#313`, mk-171.9:
    /// $040978AA and $04097A44). With rows of another length the pointer was drawn in
    /// sixteen pieces across the screen. They are given this screen's, if that is a
    /// number `MOVEQ` can hold: a width of 2032 pixels at most.
    ///
    /// For the non-turbo boards the kernel has the whole description of the screen built
    /// in, where it reads a turbo board's from registers:
    ///
    /// - monochrome ($0409762E): `MOVE.L #1120,D3; MOVE.L #1152,D2; MOVE.L #832,D4`, the
    ///   910 rows of video memory (`MOVE.L #910,D0; SUB.L D4,D0` at $0409770C) and 72
    ///   longs in a row of the pointer's (`MOVEQ #72,D5`, $040978B8 and $04097A54);
    /// - color ($04097DA2): 2304 bytes in a row, 1120 pixels shown of 1152, 832 rows,
    ///   the picture's $1D4000 bytes (three times) and, worked out from 78 rows, the
    ///   bytes after it, in place of which a `MOVE.L` of this screen's is put.
    ///
    /// OPENSTEP 4.2's kernel has the same things built in, in other instructions (read from
    /// a memory dump; the functions are at $04089D5A, monochrome, $0408A4F6, color, and
    /// $0408A642, color on a turbo board):
    ///
    /// - a turbo color board's 2 MiB as `MOVEQ #32,D5; SWAP D5; SUB.L 72(A2),D5; MOVE.L
    ///   D5,84(A2)` ($0408A712), in place of which a `MOVE.L` of what this machine has
    ///   after the picture is put; a monochrome one's 936 rows as in NeXTSTEP 3.3;
    /// - the pointer's rows for both kinds of board one after the other: `MOVEQ #70,D5;
    ///   MOVE.L D5,-8(A6); CMPI.W #313,D6; BNE.S; MOVEQ #72,D5` ($0408A014) and `MOVEQ
    ///   #70,D7; MOVE.W #313,D5; CMP.W A2,D5; BNE.S; MOVEQ #72,D7` ($0408A1AA);
    /// - a non-turbo board's description with the registers D2, D1 and D3 (monochrome,
    ///   $04089D9E) and through A1 (color, $0408A516 on), the bytes after the picture as
    ///   `MOVEA.W #78,A0; BNE.S; LEA (A0,A0.L*8),A0; MOVE.L A0,D0; ASL.L #8,D0`.
    ///
    /// `NeXTMachine` calls it regularly while a kernel may be loading.
    mutating func extendKernelVideoMemory() {
        let rowLongs = screen.width / 16
        if !turbo { return describeScreenToKernel() }
        var instructions: [(pattern: [UInt8], at: Int, value: [UInt8])] = [
            // MOVE.L #$200000,D5; SUB.L 72(A1),D5
            ([0x2A, 0x3C, 0x00, 0x20, 0x00, 0x00, 0x9A, 0xA9, 0x00, 0x48], 2, Self.longBytes(video.count)),
            // MOVE.L #936,D0; CMPI.W #313,...
            ([0x20, 0x3C, 0x00, 0x00, 0x03, 0xA8, 0x0C, 0x79, 0x01, 0x39], 2,
             Self.longBytes(screen.height + Self.spareRows(turbo: true))),
        ]
        if color {
            // OPENSTEP 4.2. MOVEQ #32,D5; SWAP D5; SUB.L 72(A2),D5; MOVE.L D5,84(A2).
            // Instead: MOVE.L #bytes,84(A2); NOP; NOP.
            instructions.append(([0x7A, 0x20, 0x48, 0x45, 0x9A, 0xAA, 0x00, 0x48, 0x25, 0x45, 0x00, 0x54], 0,
                                 [0x25, 0x7C] + Self.longBytes(video.count - Self.rowBytes(screen, color: true) * screen.height)
                                 + [0x00, 0x54, 0x4E, 0x71, 0x4E, 0x71]))
        }
        if rowLongs <= 127 {
            // ...#313...; MOVEQ #70,D5; MOVE.L D5,-n(A6)
            instructions.append(([0x01, 0x39, 0x7A, 0x46, 0x2D, 0x45, 0xFF], 3, [UInt8(rowLongs)]))
            instructions += Self.openStepPointerRows(rowLongs, turbo: true)
        }
        replace(instructions)
    }

    // The same for a non-turbo board; see `extendKernelVideoMemory`.
    private mutating func describeScreenToKernel() {
        let long = Self.longBytes
        let row = Self.rowBytes(screen, color: true), shown = long(row * screen.height)
        var instructions: [(pattern: [UInt8], at: Int, value: [UInt8])] = [
            // Monochrome. MOVE.L #1120,D3; MOVE.L #1152,D2; MOVE.L #832,D4
            ([0x26, 0x3C, 0x00, 0x00, 0x04, 0x60, 0x24, 0x3C, 0x00, 0x00, 0x04, 0x80, 0x28, 0x3C, 0x00, 0x00, 0x03, 0x40], 0,
             [0x26, 0x3C] + long(screen.width) + [0x24, 0x3C] + long(screen.width) + [0x28, 0x3C] + long(screen.height)),
            // BNE.S; MOVE.L #910,D0; SUB.L D4,D0
            ([0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x03, 0x8E, 0x90, 0x84], 4, long(screen.height + Self.spareRows(turbo: false))),
            // Color. BNE.S; MOVE.L #2304,D0; MOVE.L D0,4(A0)
            ([0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x09, 0x00, 0x21, 0x40, 0x00, 0x04], 4, long(row)),
            // MOVE.L #1120,8(A0)
            ([0x21, 0x7C, 0x00, 0x00, 0x04, 0x60, 0x00, 0x08], 2, long(screen.width)),
            // BNE.S; MOVE.L #1152,D0; MOVE.L D0,12(A0)
            ([0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x04, 0x80, 0x21, 0x40, 0x00, 0x0C], 4, long(screen.width)),
            // MOVE.L #832,16(A0)
            ([0x21, 0x7C, 0x00, 0x00, 0x03, 0x40, 0x00, 0x10], 2, long(screen.height)),
            // BNE.S; MOVE.L #$1D4000,D0; MOVE.L D0,72(A0)
            ([0x66, 0x06, 0x20, 0x3C, 0x00, 0x1D, 0x40, 0x00, 0x21, 0x40, 0x00, 0x48], 4, shown),
            // BNE.S; ORI.L #$1D4000,D0; BRA.S (twice)
            ([0x66, 0x08, 0x00, 0x80, 0x00, 0x1D, 0x40, 0x00, 0x60, 0x06], 4, shown),
            // BNE.S; MOVEA.L D0,A1; LEA (A1,D0.L*8),A1; MOVE.L A1,D0; ASL.L #8,D0; BRA.S: 78 times 2304.
            // Instead: MOVE.L #bytes,D0; BRA.S to where the BRA.S went.
            ([0x66, 0x0C, 0x22, 0x40, 0x43, 0xF1, 0x0E, 0x00, 0x20, 0x09, 0xE1, 0x80, 0x60, 0x08], 0,
             [0x20, 0x3C] + long(row * Self.spareRows(turbo: false)) + [0x60, 0x0E]),
        ]
        // OPENSTEP 4.2: the same instructions with other registers.
        instructions += [
            // Monochrome. MOVE.L #1120,D2; MOVE.L #1152,D1; MOVE.L #832,D3
            ([0x24, 0x3C, 0x00, 0x00, 0x04, 0x60, 0x22, 0x3C, 0x00, 0x00, 0x04, 0x80, 0x26, 0x3C, 0x00, 0x00, 0x03, 0x40], 0,
             [0x24, 0x3C] + long(screen.width) + [0x22, 0x3C] + long(screen.width) + [0x26, 0x3C] + long(screen.height)),
            // BNE.S; MOVE.L #910,D0; SUB.L D3,D0
            ([0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x03, 0x8E, 0x90, 0x83], 4, long(screen.height + Self.spareRows(turbo: false))),
            // Color. BNE.S; MOVE.L #2304,D0; MOVE.L D0,4(A1)
            ([0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x09, 0x00, 0x23, 0x40, 0x00, 0x04], 4, long(row)),
            // MOVE.L #1120,8(A1)
            ([0x23, 0x7C, 0x00, 0x00, 0x04, 0x60, 0x00, 0x08], 2, long(screen.width)),
            // BNE.S; MOVE.L #1152,D0; MOVE.L D0,12(A1)
            ([0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x04, 0x80, 0x23, 0x40, 0x00, 0x0C], 4, long(screen.width)),
            // MOVE.L #832,16(A1)
            ([0x23, 0x7C, 0x00, 0x00, 0x03, 0x40, 0x00, 0x10], 2, long(screen.height)),
            // BNE.S; MOVE.L #$1D4000,D0; MOVE.L D0,72(A1)
            ([0x66, 0x06, 0x20, 0x3C, 0x00, 0x1D, 0x40, 0x00, 0x23, 0x40, 0x00, 0x48], 4, shown),
            // BNE.S; ADDI.L #$1D4000,D0; BRA.S (twice)
            ([0x66, 0x08, 0x06, 0x80, 0x00, 0x1D, 0x40, 0x00, 0x60, 0x06], 4, shown),
            // MOVEA.W #78,A0; BNE.S; LEA (A0,A0.L*8),A0; MOVE.L A0,D0; ASL.L #8,D0; BRA.S: 78 times 2304.
            // Instead: MOVE.L #bytes,D0; BRA.S to where the BRA.S went.
            ([0x30, 0x7C, 0x00, 0x4E, 0x66, 0x0A, 0x41, 0xF0, 0x8E, 0x00, 0x20, 0x08, 0xE1, 0x80, 0x60, 0x0C], 0,
             [0x20, 0x3C] + long(row * Self.spareRows(turbo: false)) + [0x60, 0x14]),
        ]
        if screen.width / 16 <= 127 {
            // BNE.S; MOVEQ #72,D5; MOVE.L D5,-n(A6)
            instructions.append(([0x66, 0x06, 0x7A, 0x48, 0x2D, 0x45, 0xFF], 3, [UInt8(screen.width / 16)]))
            instructions += Self.openStepPointerRows(screen.width / 16, turbo: false)
        }
        replace(instructions)
    }

    // OPENSTEP 4.2's two functions that draw the pointer on a monochrome board have the
    // longs in a row of both kinds of board one after the other: 70 for a turbo board,
    // then 72 in its place for the others.
    private static func openStepPointerRows(_ longs: Int, turbo: Bool) -> [(pattern: [UInt8], at: Int, value: [UInt8])] {
        [
            // MOVEQ #70,D5; MOVE.L D5,-8(A6); CMPI.W #313,D6; BNE.S; MOVEQ #72,D5; MOVE.L D5,-8(A6)
            ([0x7A, 0x46, 0x2D, 0x45, 0xFF, 0xF8, 0x0C, 0x46, 0x01, 0x39, 0x66, 0x06, 0x7A, 0x48, 0x2D, 0x45, 0xFF, 0xF8],
             turbo ? 1 : 13, [UInt8(longs)]),
            // MOVEQ #70,D7; MOVE.W #313,D5; CMP.W A2,D5; BNE.S; MOVEQ #72,D7
            ([0x7E, 0x46, 0x3A, 0x3C, 0x01, 0x39, 0xBA, 0x4A, 0x66, 0x02, 0x7E, 0x48], turbo ? 1 : 11, [UInt8(longs)]),
        ]
    }

    // Each of them wherever it is in the first 2 MiB of main memory.
    private mutating func replace(_ instructions: [(pattern: [UInt8], at: Int, value: [UInt8])]) {
        for (pattern, at, value) in instructions {
            var from = 0
            while true {
                let found: Int? = ram.withUnsafeBytes { ram in
                    guard let base = ram.baseAddress else { return nil }
                    return memmem(base + from, min(ram.count, 2 << 20) - from, pattern, pattern.count)
                        .map { base.distance(to: UnsafeRawPointer($0)) }
                }
                guard let found else { break }
                ram.replaceSubrange(found + at..<found + at + value.count, with: value)
                from = found + pattern.count
            }
        }
    }

    private static func longBytes(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - $0 * 8)) } }
}

// MARK: - NeXTdimension

extension DimensionBoard {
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
