import GuestScreen
import Foundation
import Testing
import zlib
@testable import MacXTCore
@testable import MacXTMachine

/// A ROM with a display-description function of the shape `NeXTBus.describingScreen`
/// looks for, at $400, and a valid checksum.
private func screenROM(pixelsPerWord: UInt8 = 2) -> [UInt8] {
    var rom = [UInt8](repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 1, 0, 0, 0x1E])
    let function: [UInt8] = [
        0x4E, 0x56, 0x00, 0x00,                         // LINK A6,#0
        0x20, 0x6E, 0x00, 0x08,                         // MOVEA.L 8(A6),A0
        0x74, pixelsPerWord, 0x21, 0x42, 0x03, 0x24,    // MOVEQ #n,D2; MOVE.L D2,804(A0)
        0x21, 0x7C, 0x00, 0x00, 0x04, 0x60, 0x03, 0x2C, // MOVE.L #1120,812(A0)
        0x21, 0x7C, 0x00, 0x00, 0x03, 0x40, 0x03, 0x34, // MOVE.L #832,820(A0)
        0x11, 0x68, 0x00, 0x09, 0x03, 0x4C,             // MOVE.B 9(A0),844(A0)
        0x11, 0x6E, 0x00, 0x0F, 0x03, 0x4D,             // MOVE.B 15(A6),845(A0)
        0x4E, 0x5E, 0x4E, 0x75,                         // UNLK A6; RTS
    ]
    rom.replaceSubrange(0x400..<0x400 + function.count, with: function)
    rom.replaceSubrange(26..<30, with: checksum(rom))
    return rom
}

private func checksum(_ rom: [UInt8]) -> [UInt8] {
    let crc = UInt32(rom[30...].withUnsafeBytes { crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, UInt32($0.count)) })
    return (0..<4).map { UInt8(truncatingIfNeeded: crc >> (24 - $0 * 8)) }
}

private func long(_ bytes: [UInt8], _ offset: Int) -> UInt32 { bytes[offset..<offset + 4].reduce(0) { $0 << 8 | UInt32($1) } }

@Test func romDescribesAnotherScreen() throws {
    let original = screenROM()
    let rom = try NeXTBus.describingScreen(.hd, rom: original, turbo: true)
    // The function's end is a jump to the new code, which stores the sizes and then ends as before.
    #expect(Array(rom[0x41E..<0x424]) == [0x4E, 0xF9, 0x01, 0x01, 0xF0, 0x00])
    var stored: [UInt16: UInt32] = [:]
    for index in 0..<8 {
        let at = 0x1F000 + index * 8
        #expect(rom[at] == 0x21 && rom[at + 1] == 0x7C)
        stored[UInt16(rom[at + 6]) << 8 | UInt16(rom[at + 7])] = long(rom, at + 2)
    }
    let shown: UInt32 = 3840 * 1080, behind: UInt32 = 0x0C00_0000 + 3840 * 1080
    let expected: [UInt16: UInt32] = [808: 3840, 812: 1920, 816: 1920, 820: 1080, 876: shown,
                                      880: behind, 884: behind, 888: 3840 * 104]
    #expect(stored == expected)
    #expect(Array(rom[0x1F040..<0x1F050]) == Array(original[0x41E..<0x42E]))
    #expect(Array(rom[26..<30]) == checksum(rom) && Array(rom[..<26]) == Array(original[..<26]))

    // Two-bit grey: a quarter of a byte for each pixel.
    let grey = try NeXTBus.describingScreen(.hd, rom: screenROM(pixelsPerWord: 16), turbo: true)
    #expect(long(grey, 0x1F002) == 480 && long(grey, 0x1F022) == 480 * 1080)

    // A ROM without such a function is refused.
    var plain = [UInt8](repeating: 0, count: 128 * 1024)
    plain.replaceSubrange(0..<8, with: [4, 1, 0, 0, 1, 0, 0, 0x1E])
    #expect(throws: MachineError.self) { try NeXTBus.describingScreen(.hd, rom: plain, turbo: true) }


    // The non-turbo boards: color at $2C000000 and grey at $0B000000, with 78 rows after the picture.
    let station = try NeXTBus.describingScreen(.hd, rom: original, turbo: false, color: true)
    #expect(long(station, 0x1F002) == 3840 && long(station, 0x1F02A) == 0x2C00_0000 + 3840 * 1080 && long(station, 0x1F03A) == 3840 * 78)
    let cube = try NeXTBus.describingScreen(.hd, rom: screenROM(pixelsPerWord: 16), turbo: false)
    #expect(long(cube, 0x1F002) == 480 && long(cube, 0x1F02A) == 0x0B00_0000 + 480 * 1080 && long(cube, 0x1F03A) == 480 * 78)
}

// The same in the Rev 2.5 ROM of the non-turbo boards: LEA ($0B03F800,A5),SP; MOVE.L
// #$0B03A800,D5 with TST.L 16(A6); MOVE.L #$0B03AC00,232(A3) and 236(A3).
private let earlyGlobals25: [(offset: Int, bytes: [UInt8], at: Int, moved: UInt32)] = [
    (0x216, [0x4F, 0xF5, 0x01, 0x70, 0x0B, 0x03, 0xF8, 0x00], 4, 0x0B0F_F800),
    (0xCFC, [0x2A, 0x3C, 0x0B, 0x03, 0xA8, 0x00, 0x4A, 0xAE, 0x00, 0x10], 2, 0x0B0F_A800),
    (0xD16, [0x27, 0x7C, 0x0B, 0x03, 0xAC, 0x00, 0x00, 0xE8], 2, 0x0B0F_AC00),
    (0xD1E, [0x27, 0x7C, 0x0B, 0x03, 0xAC, 0x00, 0x00, 0xEC], 2, 0x0B0F_AC00),
]

@Test func monochromeROMOfANonTurboBoardKeepsItsEarlyGlobalsBehindABiggerPicture() throws {
    var original = screenROM(pixelsPerWord: 16)
    for entry in earlyGlobals25 { original.replaceSubrange(entry.offset..<entry.offset + entry.bytes.count, with: entry.bytes) }
    // The picture's end as the display's description has it is not one of them.
    original.replaceSubrange(0x2000..<0x2008, with: [0x21, 0x7C, 0x0B, 0x03, 0xA8, 0x00, 0x03, 0x74])
    original.replaceSubrange(26..<30, with: checksum(original))

    // The picture, 78 rows after it and the ROM's 22 KiB at the top: 1 MiB.
    #expect(NeXTBus.videoMemoryBytes(.hd, color: false, turbo: false) == 1 << 20)
    #expect(NeXTBus.videoMemoryBytes(.hd, color: true, turbo: false) == 8 << 20)
    let rom = try NeXTBus.describingScreen(.hd, rom: original, turbo: false)
    for entry in earlyGlobals25 {
        #expect(long(rom, entry.offset + entry.at) == entry.moved)
        #expect(Array(rom[entry.offset..<entry.offset + entry.at]) == Array(entry.bytes[..<entry.at]))
        #expect(Array(rom[(entry.offset + entry.at + 4)...].prefix(entry.bytes.count - entry.at - 4)) == Array(entry.bytes[(entry.at + 4)...]))
    }
    #expect(long(rom, 0x2002) == 0x0B03_A800 && Array(rom[26..<30]) == checksum(rom))
    let color = try NeXTBus.describingScreen(.hd, rom: original, turbo: false, color: true)
    for entry in earlyGlobals25 { #expect(Array(color[entry.offset..<entry.offset + entry.bytes.count]) == entry.bytes) }

    // The cube's video memory holds what they point to, at $0B000000.
    var bus = try NeXTBus(rom: Data(original), machine: .cube, screen: .hd)
    #expect(try bus.longRead(at: 0x0100_021A) == 0x0B0F_F800 && bus.video.count == 1 << 20)
    try bus.writeLong(0x1234_5678, at: 0x0B0F_F7FC)
    #expect(try bus.longRead(at: 0x0B0F_F7FC) == 0x1234_5678 && long(bus.video, 0xFF7FC) == 0x1234_5678)
}

@Test(arguments: [MachineType.colorStation, .cube]) func nonTurboMachineWithAnHDScreen(machine: MachineType) throws {
    var bus = try NeXTBus(rom: Data(screenROM(pixelsPerWord: machine.isColor ? 2 : 16)), machine: machine, screen: .hd)
    let standard = try NeXTBus(rom: Data(screenROM()), machine: machine)
    #expect(bus.screen == .hd && bus.rowPixels == 1920 && standard.rowPixels == 1152)
    #expect(bus.video.count == (machine.isColor ? 8 : 1) << 20 && standard.video.count == (machine.isColor ? 2 << 20 : 256 << 10))
    let frame: [UInt8]
    if machine.isColor {
        try bus.writeWord(0x0F00, at: 0x2C00_0000 + UInt32(3840 * 1080 - 2))
        frame = bus.rgbaFrame()
        #expect(Array(frame.suffix(4)) == [0, 255, 0, 255])
    } else {
        try bus.writeByte(0x03, at: 0x0B00_0000 + UInt32(480 * 1080 - 1))
        frame = bus.rgbaFrame()
        #expect(Array(frame.suffix(8)) == [255, 255, 255, 255, 0, 0, 0, 255])
    }
    #expect(frame.count == 1920 * 1080 * 4 && standard.rgbaFrame().count == 1120 * 832 * 4)
}

// The kernel's description of a non-turbo board's screen (mk-171.9), with the address it
// compares for the kind of board, $040C4358.
private let greyRecord: [UInt8] = [0x26, 0x3C, 0x00, 0x00, 0x04, 0x60, 0x24, 0x3C, 0x00, 0x00, 0x04, 0x80, 0x28, 0x3C, 0x00, 0x00, 0x03, 0x40]
private let greyRows: [UInt8] = [0x0C, 0x79, 0x01, 0x39, 0x04, 0x0C, 0x43, 0x58, 0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x03, 0x8E, 0x90, 0x84]
private let greyPointer: [UInt8] = [0xBC, 0x79, 0x04, 0x0C, 0x43, 0x58, 0x66, 0x06, 0x7A, 0x48, 0x2D, 0x45, 0xFF, 0xF8]
private let colorRecord: [(offset: Int, bytes: [UInt8], changed: [UInt8])] = [
    (0x97DC0, [0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x09, 0x00, 0x21, 0x40, 0x00, 0x04],
     [0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x0F, 0x00, 0x21, 0x40, 0x00, 0x04]),               // 3840 bytes in a row
    (0x97DCC, [0x21, 0x7C, 0x00, 0x00, 0x04, 0x60, 0x00, 0x08], [0x21, 0x7C, 0x00, 0x00, 0x07, 0x80, 0x00, 0x08]),
    (0x97DE0, [0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x04, 0x80, 0x21, 0x40, 0x00, 0x0C],
     [0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x07, 0x80, 0x21, 0x40, 0x00, 0x0C]),
    (0x97DEC, [0x21, 0x7C, 0x00, 0x00, 0x03, 0x40, 0x00, 0x10], [0x21, 0x7C, 0x00, 0x00, 0x04, 0x38, 0x00, 0x10]),
    (0x97E52, [0x66, 0x06, 0x20, 0x3C, 0x00, 0x1D, 0x40, 0x00, 0x21, 0x40, 0x00, 0x48],
     [0x66, 0x06, 0x20, 0x3C, 0x00, 0x3F, 0x48, 0x00, 0x21, 0x40, 0x00, 0x48]),               // 3840 times 1080
    (0x97E78, [0x66, 0x08, 0x00, 0x80, 0x00, 0x1D, 0x40, 0x00, 0x60, 0x06], [0x66, 0x08, 0x00, 0x80, 0x00, 0x3F, 0x48, 0x00, 0x60, 0x06]),
    (0x97EAA, [0x66, 0x08, 0x00, 0x80, 0x00, 0x1D, 0x40, 0x00, 0x60, 0x06], [0x66, 0x08, 0x00, 0x80, 0x00, 0x3F, 0x48, 0x00, 0x60, 0x06]),
    // MOVEQ #78,D0; CMP.W ...,D1; then 78 times 2304 by LEA and ASL, which becomes MOVE.L #78 * 3840,D0; BRA.S.
    (0x97ECC, [0x70, 0x4E, 0xB2, 0x79, 0x04, 0x0C, 0x43, 0x58, 0x66, 0x0C, 0x22, 0x40, 0x43, 0xF1, 0x0E, 0x00, 0x20, 0x09, 0xE1, 0x80, 0x60, 0x08],
     [0x70, 0x4E, 0xB2, 0x79, 0x04, 0x0C, 0x43, 0x58, 0x20, 0x3C, 0x00, 0x04, 0x92, 0x00, 0x60, 0x0E, 0x20, 0x09, 0xE1, 0x80, 0x60, 0x08]),
]

@Test func kernelIsGivenTheScreenOfANonTurboBoard() throws {
    for machine in [MachineType.cube, .colorStation] {
        var bus = try NeXTBus(rom: Data(screenROM(pixelsPerWord: machine.isColor ? 2 : 16)), machine: machine, screen: .hd)
        bus.ram.replaceSubrange(0x9762E..<0x9762E + greyRecord.count, with: greyRecord)
        bus.ram.replaceSubrange(0x97702..<0x97702 + greyRows.count, with: greyRows)
        bus.ram.replaceSubrange(0x978B0..<0x978B0 + greyPointer.count, with: greyPointer)
        bus.ram.replaceSubrange(0x97A4C..<0x97A4C + greyPointer.count, with: greyPointer)
        for entry in colorRecord { bus.ram.replaceSubrange(entry.offset..<entry.offset + entry.bytes.count, with: entry.bytes) }
        // A turbo board's own instructions are not this machine's to change, nor is anything past the kernel.
        let turbo: [UInt8] = [0x2A, 0x3C, 0x00, 0x20, 0x00, 0x00, 0x9A, 0xA9, 0x00, 0x48]
        bus.ram.replaceSubrange(0x97FC6..<0x97FC6 + turbo.count, with: turbo)
        bus.ram.replaceSubrange(0x30_0000..<0x30_0000 + greyRecord.count, with: greyRecord)
        bus.extendKernelVideoMemory()
        #expect(Array(bus.ram[0x9762E..<0x9762E + greyRecord.count])
                == [0x26, 0x3C, 0x00, 0x00, 0x07, 0x80, 0x24, 0x3C, 0x00, 0x00, 0x07, 0x80, 0x28, 0x3C, 0x00, 0x00, 0x04, 0x38])
        // 1080 rows and 78 after them; 120 longs in a row.
        #expect(Array(bus.ram[0x97702..<0x97702 + greyRows.count]) == Array(greyRows[..<12]) + [0x00, 0x00, 0x04, 0x86, 0x90, 0x84])
        for offset in [0x978B0, 0x97A4C] {
            #expect(Array(bus.ram[offset..<offset + greyPointer.count]) == Array(greyPointer[..<9]) + [120] + Array(greyPointer[10...]))
        }
        for entry in colorRecord { #expect(Array(bus.ram[entry.offset..<entry.offset + entry.bytes.count]) == entry.changed) }
        #expect(Array(bus.ram[0x97FC6..<0x97FC6 + turbo.count]) == turbo)
        #expect(Array(bus.ram[0x30_0000..<0x30_0000 + greyRecord.count]) == greyRecord)
    }
    // A turbo board's kernel reads the size from registers: these stay.
    var turbo = try NeXTBus(rom: Data(screenROM()), machine: .colorStationTurbo, screen: .hd)
    turbo.ram.replaceSubrange(0x9762E..<0x9762E + greyRecord.count, with: greyRecord)
    for entry in colorRecord { turbo.ram.replaceSubrange(entry.offset..<entry.offset + entry.bytes.count, with: entry.bytes) }
    turbo.extendKernelVideoMemory()
    #expect(Array(turbo.ram[0x9762E..<0x9762E + greyRecord.count]) == greyRecord)
    for entry in colorRecord { #expect(Array(turbo.ram[entry.offset..<entry.offset + entry.bytes.count]) == entry.bytes) }
}

// OPENSTEP 4.2's kernel, where it is in memory: the description of a non-turbo board's
// screen (monochrome at $04089D9E, color from $0408A516), and the two functions that
// draw the pointer on a monochrome board ($0408A014, $0408A1AA) with the longs in a row
// of a turbo board first and of the others after.
private let openStepRecord: [(offset: Int, bytes: [UInt8], changed: [UInt8])] = [
    (0x89D9E, [0x24, 0x3C, 0x00, 0x00, 0x04, 0x60, 0x22, 0x3C, 0x00, 0x00, 0x04, 0x80, 0x26, 0x3C, 0x00, 0x00, 0x03, 0x40],
     [0x24, 0x3C, 0x00, 0x00, 0x07, 0x80, 0x22, 0x3C, 0x00, 0x00, 0x07, 0x80, 0x26, 0x3C, 0x00, 0x00, 0x04, 0x38]),
    // MOVE.L #936,D0; CMPI.W #313,...; BNE.S; MOVE.L #910,D0; SUB.L D3,D0: 1080 rows and 78 after them
    (0x89E6C, [0x20, 0x3C, 0x00, 0x00, 0x03, 0xA8, 0x0C, 0x79, 0x01, 0x39, 0x04, 0x0C, 0x32, 0xD0, 0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x03, 0x8E, 0x90, 0x83],
     [0x20, 0x3C, 0x00, 0x00, 0x03, 0xA8, 0x0C, 0x79, 0x01, 0x39, 0x04, 0x0C, 0x32, 0xD0, 0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x04, 0x86, 0x90, 0x83]),
    (0x8A516, [0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x09, 0x00, 0x23, 0x40, 0x00, 0x04],
     [0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x0F, 0x00, 0x23, 0x40, 0x00, 0x04]),
    (0x8A522, [0x23, 0x7C, 0x00, 0x00, 0x04, 0x60, 0x00, 0x08], [0x23, 0x7C, 0x00, 0x00, 0x07, 0x80, 0x00, 0x08]),
    (0x8A534, [0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x04, 0x80, 0x23, 0x40, 0x00, 0x0C],
     [0x66, 0x06, 0x20, 0x3C, 0x00, 0x00, 0x07, 0x80, 0x23, 0x40, 0x00, 0x0C]),
    (0x8A540, [0x23, 0x7C, 0x00, 0x00, 0x03, 0x40, 0x00, 0x10], [0x23, 0x7C, 0x00, 0x00, 0x04, 0x38, 0x00, 0x10]),
    (0x8A5A0, [0x66, 0x06, 0x20, 0x3C, 0x00, 0x1D, 0x40, 0x00, 0x23, 0x40, 0x00, 0x48],
     [0x66, 0x06, 0x20, 0x3C, 0x00, 0x3F, 0x48, 0x00, 0x23, 0x40, 0x00, 0x48]),
    (0x8A5C2, [0x66, 0x08, 0x06, 0x80, 0x00, 0x1D, 0x40, 0x00, 0x60, 0x06], [0x66, 0x08, 0x06, 0x80, 0x00, 0x3F, 0x48, 0x00, 0x60, 0x06]),
    (0x8A5F2, [0x66, 0x08, 0x06, 0x80, 0x00, 0x1D, 0x40, 0x00, 0x60, 0x06], [0x66, 0x08, 0x06, 0x80, 0x00, 0x3F, 0x48, 0x00, 0x60, 0x06]),
    // 78 times 2304 by LEA and ASL, which becomes MOVE.L #78 * 3840,D0; BRA.S to the same place.
    (0x8A616, [0x30, 0x7C, 0x00, 0x4E, 0x66, 0x0A, 0x41, 0xF0, 0x8E, 0x00, 0x20, 0x08, 0xE1, 0x80, 0x60, 0x0C],
     [0x20, 0x3C, 0x00, 0x04, 0x92, 0x00, 0x60, 0x14, 0x8E, 0x00, 0x20, 0x08, 0xE1, 0x80, 0x60, 0x0C]),
]
private let openStepPointer: [(offset: Int, bytes: [UInt8], turbo: Int, other: Int)] = [
    (0x8A014, [0x7A, 0x46, 0x2D, 0x45, 0xFF, 0xF8, 0x0C, 0x46, 0x01, 0x39, 0x66, 0x06, 0x7A, 0x48, 0x2D, 0x45, 0xFF, 0xF8], 1, 13),
    (0x8A1AA, [0x7E, 0x46, 0x3A, 0x3C, 0x01, 0x39, 0xBA, 0x4A, 0x66, 0x02, 0x7E, 0x48], 1, 11),
]
// A turbo color board's 2 MiB of video memory less the picture: MOVEQ #32,D5; SWAP D5;
// SUB.L 72(A2),D5; MOVE.L D5,84(A2) at $0408A712.
private let openStepTurboRest: [UInt8] = [0x7A, 0x20, 0x48, 0x45, 0x9A, 0xAA, 0x00, 0x48, 0x25, 0x45, 0x00, 0x54]

@Test func openStepKernelIsGivenTheScreen() throws {
    func load(_ bus: inout NeXTBus) {
        for entry in openStepRecord { bus.ram.replaceSubrange(entry.offset..<entry.offset + entry.bytes.count, with: entry.bytes) }
        for entry in openStepPointer { bus.ram.replaceSubrange(entry.offset..<entry.offset + entry.bytes.count, with: entry.bytes) }
        bus.ram.replaceSubrange(0x8A712..<0x8A712 + openStepTurboRest.count, with: openStepTurboRest)
        bus.ram.replaceSubrange(0x30_0000..<0x30_0000 + openStepTurboRest.count, with: openStepTurboRest) // not where a kernel is
    }
    func pointer(_ bus: NeXTBus, _ entry: (offset: Int, bytes: [UInt8], turbo: Int, other: Int), changedAt: Int) -> Bool {
        var expected = entry.bytes
        expected[changedAt] = 120 // 1920 pixels at two bits each are 120 longs
        return Array(bus.ram[entry.offset..<entry.offset + entry.bytes.count]) == expected
    }
    // The non-turbo boards: the whole description, and the second count of the pointer's rows.
    for machine in [MachineType.cube, .colorStation] {
        var bus = try NeXTBus(rom: Data(screenROM(pixelsPerWord: machine.isColor ? 2 : 16)), machine: machine, screen: .hd)
        load(&bus)
        bus.extendKernelVideoMemory()
        for entry in openStepRecord { #expect(Array(bus.ram[entry.offset..<entry.offset + entry.bytes.count]) == entry.changed) }
        for entry in openStepPointer { #expect(pointer(bus, entry, changedAt: entry.other)) }
        #expect(Array(bus.ram[0x8A712..<0x8A712 + openStepTurboRest.count]) == openStepTurboRest)
    }
    // The turbo boards read the size from registers: the rows after the picture and the
    // first count of the pointer's rows are all there is to change.
    for machine in [MachineType.cubeTurbo, .colorStationTurbo] {
        var bus = try NeXTBus(rom: Data(screenROM(pixelsPerWord: machine.isColor ? 2 : 16)), machine: machine, screen: .hd)
        load(&bus)
        bus.extendKernelVideoMemory()
        for entry in openStepRecord where entry.offset != 0x89E6C {
            #expect(Array(bus.ram[entry.offset..<entry.offset + entry.bytes.count]) == entry.bytes)
        }
        // 1080 rows and 104 after them on a monochrome board.
        #expect(long(bus.ram, 0x89E6E) == 1080 + 104 && long(bus.ram, 0x89E7E) == 910)
        for entry in openStepPointer { #expect(pointer(bus, entry, changedAt: entry.turbo)) }
        if machine.isColor {
            // MOVE.L #8 MiB - 3840 * 1080,84(A2); NOP; NOP
            #expect(Array(bus.ram[0x8A712..<0x8A712 + openStepTurboRest.count])
                    == [0x25, 0x7C, 0x00, 0x40, 0xB8, 0x00, 0x00, 0x54, 0x4E, 0x71, 0x4E, 0x71])
        } else {
            #expect(Array(bus.ram[0x8A712..<0x8A712 + openStepTurboRest.count]) == openStepTurboRest)
        }
        #expect(Array(bus.ram[0x30_0000..<0x30_0000 + openStepTurboRest.count]) == openStepTurboRest)
    }
}

/// After a reset the machine looks for a kernel being loaded again, from the start.
@Test func resetMachineAdjustsTheNextKernel() throws {
    var rom = screenROM()
    rom.replaceSubrange(0x1E..<0x20, with: [0x60, 0xFE]) // BRA.S to itself, in the ROM
    rom.replaceSubrange(26..<30, with: checksum(rom))
    let machine = try NeXTMachine(rom: Data(rom), model: .m68040, machine: .colorStationTurbo, screen: .hd)
    try machine.run(instructions: 3_500_000)
    try machine.reset()
    machine.bus.ram.replaceSubrange(0x8A712..<0x8A712 + openStepTurboRest.count, with: openStepTurboRest)
    try machine.run(instructions: 1_500_000)
    #expect(Array(machine.bus.ram[0x8A712..<0x8A714]) == [0x25, 0x7C])
}

// What a turbo ROM does with the top of a monochrome board's 256 KiB of video memory
// while it starts: ADDA.L #$3F800,SP; ADDI.L #$3FE00,D4 (twice); and ADDI.L #$40000,D0
// with MOVE.L D0,232(A3) (twice).
private let earlyGlobals: [(offset: Int, bytes: [UInt8], moved: UInt32)] = [
    (0x4D0, [0xDF, 0xFC, 0x00, 0x03, 0xF8, 0x00], 0x000F_F800),
    (0x1020, [0x06, 0x84, 0x00, 0x03, 0xFE, 0x00], 0x000F_FE00),
    (0x1170, [0x06, 0x84, 0x00, 0x03, 0xFE, 0x00], 0x000F_FE00),
    (0x1052, [0x06, 0x80, 0x00, 0x04, 0x00, 0x00, 0x27, 0x40, 0x00, 0xE8], 0x0010_0000),
    (0x11A6, [0x06, 0x80, 0x00, 0x04, 0x00, 0x00, 0x27, 0x40, 0x00, 0xE8], 0x0010_0000),
]

@Test func monochromeTurboROMKeepsItsEarlyGlobalsBehindABiggerPicture() throws {
    var original = screenROM(pixelsPerWord: 16)
    for entry in earlyGlobals { original.replaceSubrange(entry.offset..<entry.offset + entry.bytes.count, with: entry.bytes) }
    // The same sum without what follows it is something else, and stays.
    original.replaceSubrange(0x2000..<0x2006, with: [0x06, 0x80, 0x00, 0x04, 0x00, 0x00])
    original.replaceSubrange(26..<30, with: checksum(original))

    // 1920 by 1080 in two-bit grey takes 1 MiB of video memory, with the ROM's 2 KiB at its top.
    // (Each address moves up by the 768 KiB that video memory has grown.)
    #expect(NeXTBus.videoMemoryBytes(.hd, color: false, turbo: true) == 1 << 20)
    let rom = try NeXTBus.describingScreen(.hd, rom: original, turbo: true)
    for entry in earlyGlobals {
        #expect(long(rom, entry.offset + 2) == entry.moved)
        #expect(Array(rom[entry.offset..<entry.offset + 2]) == Array(entry.bytes[..<2]))
        #expect(Array(rom[(entry.offset + 6)...].prefix(entry.bytes.count - 6)) == Array(entry.bytes[6...]))
    }
    #expect(long(rom, 0x2002) == 0x0004_0000)
    #expect(Array(rom[26..<30]) == checksum(rom))
    #expect(NeXTBus.movingEarlyGlobals(in: original, to: 1 << 20)[0x4D0..<0x4D6] == [0xDF, 0xFC, 0x00, 0x0F, 0xF8, 0x00])

    // A color board starts in main memory: its ROM keeps those instructions as they are.
    let color = try NeXTBus.describingScreen(.hd, rom: original, turbo: true, color: true)
    for entry in earlyGlobals { #expect(Array(color[entry.offset..<entry.offset + entry.bytes.count]) == entry.bytes) }

    // The machine's ROM has them moved, and its video memory holds what they point to.
    var bus = try NeXTBus(rom: Data(original), machine: .cubeTurbo, screen: .hd)
    #expect(try bus.longRead(at: 0x0100_04D2) == 0x000F_F800 && bus.video.count == 1 << 20)
    try bus.writeLong(0x1234_5678, at: 0x0C0F_F7FC)
    #expect(try bus.longRead(at: 0x0C0F_F7FC) == 0x1234_5678 && long(bus.video, 0xFF7FC) == 0x1234_5678)
    var station = try NeXTBus(rom: Data(original), machine: .colorStationTurbo, screen: .hd)
    #expect(try station.longRead(at: 0x0100_04D2) == 0x0003_F800)
    // A picture whose rows end within 2 KiB of a power of two gets the next one.
    #expect(NeXTBus.videoMemoryBytes(ScreenSize(width: 1680, height: 1144), color: false, turbo: true) == 1 << 20)
    #expect(420 * (1144 + 104) > (1 << 19) - 0x800 && 420 * (1144 + 104) <= 1 << 19)
}

@Test(arguments: [MachineType.colorStationTurbo, .cubeTurbo]) func turboMachineWithAnHDScreen(machine: MachineType) throws {
    var bus = try NeXTBus(rom: Data(screenROM(pixelsPerWord: machine.isColor ? 2 : 16)), machine: machine, screen: .hd)
    var standard = try NeXTBus(rom: Data(screenROM()), machine: machine)
    // The display counts NeXTSTEP reads its screen size from, whatever timing is written.
    #expect(try standard.longRead(at: 0x0220_0088) & 0xFFF == 280 && standard.longRead(at: 0x0220_008C) & 0xFFF == 832)
    #expect(try bus.longRead(at: 0x0220_0088) & 0xFFF == 480 && bus.longRead(at: 0x0220_008C) & 0xFFF == 1080)
    try bus.writeLong(0x3104_8118, at: 0x0220_0088)
    try bus.writeLong(0x1043_0340, at: 0x0220_008C)
    bus.resetDevices()
    #expect(try bus.longRead(at: 0x0220_0088) == 480 && bus.longRead(at: 0x0220_008C) == 1080)

    // Video memory holds the picture and the rows after it; its last pixel is drawn last.
    #expect(bus.video.count == (machine.isColor ? 8 : 1) << 20 && bus.rowPixels == 1920)
    let frame: [UInt8]
    if machine.isColor {
        try bus.writeWord(0x0F00, at: 0x0C00_0000 + UInt32(3840 * 1080 - 2))
        frame = bus.rgbaFrame()
        #expect(Array(frame.suffix(4)) == [0, 255, 0, 255])
    } else {
        try bus.writeByte(0x03, at: 0x0C00_0000 + UInt32(480 * 1080 - 1))
        frame = bus.rgbaFrame()
        #expect(Array(frame.suffix(8)) == [255, 255, 255, 255, 0, 0, 0, 255])
    }
    #expect(frame.count == 1920 * 1080 * 4)
    #expect(standard.rgbaFrame().count == 1120 * 832 * 4)
}

@Test func kernelIsGivenTheExtentOfVideoMemory() throws {
    var bus = try NeXTBus(rom: Data(screenROM()), machine: .colorStationTurbo, screen: .hd)
    let color: [UInt8] = [0x2A, 0x3C, 0x00, 0x20, 0x00, 0x00, 0x9A, 0xA9, 0x00, 0x48, 0x23, 0x45, 0x00, 0x54]
    let grey: [UInt8] = [0x20, 0x3C, 0x00, 0x00, 0x03, 0xA8, 0x0C, 0x79, 0x01, 0x39, 0x04, 0x0C, 0x43, 0x58]
    bus.ram.replaceSubrange(0x97FC6..<0x97FC6 + color.count, with: color)
    bus.ram.replaceSubrange(0x976FC..<0x976FC + grey.count, with: grey)
    bus.ram.replaceSubrange(0x30_0000..<0x30_0000 + color.count, with: color) // not where a kernel is
    // The two functions that draw the pointer on a monochrome board: 70 longs in a row
    // on a turbo board, 72 on the others.
    let show: [UInt8] = [0x3C, 0x3C, 0x01, 0x39, 0x7A, 0x46, 0x2D, 0x45, 0xFF, 0xF8, 0xBC, 0x79, 0x04, 0x0C, 0x43, 0x58,
                         0x66, 0x06, 0x7A, 0x48, 0x2D, 0x45, 0xFF, 0xF8]
    let hide: [UInt8] = [0x32, 0x7C, 0x01, 0x39, 0x7A, 0x46, 0x2D, 0x45, 0xFF, 0xFC]
    bus.ram.replaceSubrange(0x978A6..<0x978A6 + show.count, with: show)
    bus.ram.replaceSubrange(0x97A40..<0x97A40 + hide.count, with: hide)
    bus.ram.replaceSubrange(0x1000..<0x1004, with: [0x7A, 0x46, 0x2D, 0x45]) // without the #313 before it
    bus.extendKernelVideoMemory()
    // 1920 pixels at two bits each are 120 longs.
    #expect(Array(bus.ram[0x978A6..<0x978A6 + show.count]) == Array(show[..<5]) + [120] + Array(show[6...]))
    #expect(Array(bus.ram[0x97A40..<0x97A40 + hide.count]) == Array(hide[..<5]) + [120] + Array(hide[6...]))
    #expect(Array(bus.ram[0x1000..<0x1004]) == [0x7A, 0x46, 0x2D, 0x45])
    #expect(long(bus.ram, 0x97FC8) == 8 << 20 && Array(bus.ram[0x97FCC..<0x97FD4]) == Array(color[6...]))
    #expect(long(bus.ram, 0x976FE) == 1080 + 104 && Array(bus.ram[0x97702..<0x9770A]) == Array(grey[6...]))
    #expect(long(bus.ram, 0x30_0002) == 0x0020_0000)
}

/// A kernel brought into memory while the machine runs is adjusted before it starts.
@Test func runningMachineAdjustsALoadingKernel() throws {
    var rom = screenROM()
    rom.replaceSubrange(0x1E..<0x20, with: [0x60, 0xFE]) // BRA.S to itself, in the ROM
    rom.replaceSubrange(26..<30, with: checksum(rom))
    let machine = try NeXTMachine(rom: Data(rom), model: .m68040, machine: .colorStationTurbo, screen: .hd)
    try machine.run(instructions: 1_500_000)
    let color: [UInt8] = [0x2A, 0x3C, 0x00, 0x20, 0x00, 0x00, 0x9A, 0xA9, 0x00, 0x48]
    machine.bus.ram.replaceSubrange(0x97FC6..<0x97FC6 + color.count, with: color)
    try machine.run(instructions: 1_500_000)
    #expect(long(machine.bus.ram, 0x97FC8) == 8 << 20)

    let standard = try NeXTMachine(rom: Data(rom), model: .m68040, machine: .colorStationTurbo)
    standard.bus.ram.replaceSubrange(0x97FC6..<0x97FC6 + color.count, with: color)
    try standard.run(instructions: 1_500_000)
    #expect(long(standard.bus.ram, 0x97FC8) == 0x0020_0000)
}

/// The guest's own programs run at the addresses of the ROM, in user mode: they do not
/// keep the search for a kernel going once the time for one to be loaded has passed.
@Test func kernelSearchEndsWhileTheGuestsProgramsRun() throws {
    var rom = screenROM()
    rom.replaceSubrange(0x1E..<0x24, with: [0x46, 0xFC, 0x07, 0x00, 0x60, 0xFE]) // MOVE.W #$0700,SR (user mode); BRA.S to itself
    rom.replaceSubrange(26..<30, with: checksum(rom))
    let machine = try NeXTMachine(rom: Data(rom), model: .m68040, machine: .colorStationTurbo, screen: .hd)
    let color: [UInt8] = [0x2A, 0x3C, 0x00, 0x20, 0x00, 0x00, 0x9A, 0xA9, 0x00, 0x48]
    // Within that time a kernel is adjusted.
    try machine.run(instructions: 1_500_000, skippingIdle: true)
    machine.bus.ram.replaceSubrange(0x97FC6..<0x97FC6 + color.count, with: color)
    try machine.run(instructions: 1_500_000, skippingIdle: true)
    #expect(long(machine.bus.ram, 0x97FC8) == 8 << 20)
    // After it, memory is left alone.
    try machine.run(instructions: 500_000_000, skippingIdle: true)
    machine.bus.ram.replaceSubrange(0x97FC6..<0x97FC6 + color.count, with: color)
    try machine.run(instructions: 3_000_000, skippingIdle: true)
    #expect(long(machine.bus.ram, 0x97FC8) == 0x0020_0000)
}

/// A guest that restarts goes back through the ROM, which starts the kernel search again
/// after it had ended: no `reset()` of the machine is involved.
@Test func kernelSearchStartsAgainWhenTheGuestRestartsThroughTheROM() throws {
    // The ROM spends about 2.8 million instructions at its start (the search is begun
    // there), then jumps to a program in RAM that does nothing.
    var rom = screenROM()
    let start: [UInt8] = [
        0x20, 0x3C, 0x00, 0x15, 0x5C, 0xC0,   // MOVE.L #1,400,000,D0
        0x53, 0x80, 0x66, 0xFC,               // SUBQ.L #1,D0; BNE.S back
        0x4E, 0xF9, 0x04, 0x00, 0x10, 0x00,   // JMP $04001000
    ]
    rom.replaceSubrange(0x1E..<0x1E + start.count, with: start)
    rom.replaceSubrange(26..<30, with: checksum(rom))
    let machine = try NeXTMachine(rom: Data(rom), model: .m68040, machine: .colorStationTurbo, screen: .hd)
    let color: [UInt8] = [0x2A, 0x3C, 0x00, 0x20, 0x00, 0x00, 0x9A, 0xA9, 0x00, 0x48]
    let idle: [UInt8] = [0x60, 0xFE]                                 // BRA.S to itself
    let restart: [UInt8] = [0x4E, 0xF9, 0x01, 0x00, 0x00, 0x1E]      // JMP to the ROM's start
    machine.bus.ram.replaceSubrange(0x1000..<0x1002, with: idle)

    // The first kernel is adjusted, as it is loaded after the ROM has run.
    try machine.run(instructions: 4_000_000, skippingIdle: true)
    machine.bus.ram.replaceSubrange(0x97FC6..<0x97FC6 + color.count, with: color)
    try machine.run(instructions: 2_000_000, skippingIdle: true)
    #expect(long(machine.bus.ram, 0x97FC8) == 8 << 20)

    // Each change keeps it going: loads 32 million instructions apart, 64 after the first, are
    // all adjusted.
    for _ in 0..<2 {
        try machine.run(instructions: 30_000_000, skippingIdle: true)
        machine.bus.ram.replaceSubrange(0x97FC6..<0x97FC6 + color.count, with: color)
        try machine.run(instructions: 2_000_000, skippingIdle: true)
        #expect(long(machine.bus.ram, 0x97FC8) == 8 << 20)
    }

    // The search ends a while after it last changed something.
    try machine.run(instructions: 100_000_000, skippingIdle: true)
    machine.bus.ram.replaceSubrange(0x97FC6..<0x97FC6 + color.count, with: color)
    try machine.run(instructions: 3_000_000, skippingIdle: true)
    #expect(long(machine.bus.ram, 0x97FC8) == 0x0020_0000)

    // The guest restarts: the ROM runs again, and the next kernel is adjusted.
    machine.bus.ram.replaceSubrange(0x1000..<0x1000 + restart.count, with: restart)
    try machine.run(instructions: 5_000_000, skippingIdle: true)
    machine.bus.ram.replaceSubrange(0x97FC6..<0x97FC6 + color.count, with: color)
    try machine.run(instructions: 2_000_000, skippingIdle: true)
    #expect(long(machine.bus.ram, 0x97FC8) == 8 << 20)
}

@Test func screenSizesHaveTheirMenuAndOptionNames() {
    #expect(ScreenSize.all == [.standard, .hd, .hd1088, .wide1280, .mid1280])
    #expect(ScreenSize.all.map(\.name) == ["1120 × 832", "1920 × 1080", "1920 × 1088", "2048 × 1280", "1680 × 1280"])
    #expect(ScreenSize.all.map(\.option) == ["1120x832", "1920x1080", "1920x1088", "2048x1280", "1680x1280"])
}

@Test func windowSizesAreWholeFractionsOfTheGuestScreen() {
    #expect(ScreenSize.windowScales == [50, 75, 100, 125, 150, 200])
    #expect(ScreenSize.hd.windowContentSize(percent: 100) == CGSize(width: 1920, height: 1080))
    #expect(ScreenSize.hd.windowContentSize(percent: 50) == CGSize(width: 960, height: 540))
    #expect(ScreenSize.hd.windowContentSize(percent: 125) == CGSize(width: 2400, height: 1350))
    #expect(ScreenSize.standard.windowContentSize(percent: 75) == CGSize(width: 840, height: 624))
    #expect(ScreenSize.standard.windowContentSize(percent: 200) == CGSize(width: 2240, height: 1664))
    for screen in [ScreenSize.standard, .hd] {
        for percent in ScreenSize.windowScales {
            #expect(screen.windowScale(contentSize: screen.windowContentSize(percent: percent)) == percent)
        }
    }
    // A size dragged to, or another screen's, is none of them.
    #expect(ScreenSize.hd.windowScale(contentSize: CGSize(width: 1180, height: 664)) == nil)
    #expect(ScreenSize.hd.windowScale(contentSize: CGSize(width: 1120, height: 832)) == nil)
}

@Test func aNewWindowStartsAtTheLargestSizeThatFitsUpToFullSize() {
    // Room for everything: the guest's own size, never larger.
    #expect(ScreenSize.startingWindowScale { _ in true } == 100)
    // A Mac screen too small for full size: the next step down that fits.
    #expect(ScreenSize.startingWindowScale { $0 <= 75 } == 75)
    #expect(ScreenSize.startingWindowScale { $0 <= 50 } == 50)
    // Room only for sizes above full size cannot happen, but is not taken either.
    #expect(ScreenSize.startingWindowScale { $0 > 100 } == 50)
    // No step fits: the smallest there is.
    #expect(ScreenSize.startingWindowScale { _ in false } == 50)
    // What "fits" means for a 1440 x 900 Mac screen with a 28-point title bar, as the view asks it.
    for (screen, expected) in [(ScreenSize.standard, 100), (ScreenSize.hd, 75)] {
        let scale = ScreenSize.startingWindowScale { percent in
            let content = screen.windowContentSize(percent: percent)
            return content.width <= 1440 && content.height + 28 <= 900
        }
        #expect(scale == expected)
    }
}

struct BankedScreenPatchTests {
    private let pointer: [UInt8] = [0x7A, 0x46, 0x2D, 0x45, 0xFF, 0xF8, 0x0C, 0x46, 0x01, 0x39, 0x66, 0x06, 0x7A, 0x48, 0x2D, 0x45, 0xFF, 0xF8]

    private func load(_ bus: inout NeXTBus, at offset: Int) throws {
        for (index, byte) in pointer.enumerated() {
            try bus.writeByte(byte, at: NeXTBus.ramBase + UInt32(offset + index))
        }
    }

    private func check(_ bus: inout NeXTBus, at offset: Int, turbo: Bool) throws {
        let changed = turbo ? 1 : 13
        let address = NeXTBus.ramBase + UInt32(offset + changed)
        let version = bus.codeVersion(at: address)
        let patched = bus.extendKernelVideoMemory()
        #expect(patched)
        var expected = pointer
        expected[changed] = 120
        let actual = try pointer.indices.map { try bus.readByte(at: NeXTBus.ramBase + UInt32(offset + $0)) }
        #expect(actual == expected)
        #expect(bus.codeVersion(at: address) != version)
        let epoch = bus.ramEpoch
        let repeated = bus.extendKernelVideoMemory()
        #expect(!repeated)
        #expect(bus.ramEpoch == epoch)
        try bus.writeByte(pointer[changed], at: address)
        let reapplied = bus.extendKernelVideoMemory()
        #expect(reapplied)
        #expect(try bus.readByte(at: address) == 120)
    }

    @Test func mirrorsAndCrossings() throws {
        for offset in [0x10_1000, 0x10_0000 - 1, 0x10_0000 - 13, 0x10_0000 - 14, 4090] {
            var bus = try NeXTBus(rom: Data(screenROM(pixelsPerWord: 16)), machine: .cube,
                                  screen: .hd, ramBankMegabytes: [1, 0, 0, 0])
            let initial = bus.extendKernelVideoMemory()
            #expect(!initial)
            try load(&bus, at: offset)
            try check(&bus, at: offset, turbo: false)
            #expect(bus.ram[0x10_0000..<0x20_0000].allSatisfy { $0 == 0 })
        }
    }

    @Test(arguments: MachineType.allCases)
    func emptyFirstBank(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        var bus = try NeXTBus(rom: Data(screenROM(pixelsPerWord: board.isColor ? 2 : 16)), machine: board,
                              screen: .hd, ramBankMegabytes: [0, small, 0, 0])
        bus.ram.replaceSubrange(100..<100 + pointer.count, with: pointer)
        let epoch = bus.ramEpoch
        let changed = bus.extendKernelVideoMemory()
        #expect(!changed)
        #expect(bus.ramEpoch == epoch)
        #expect(Array(bus.ram[100..<100 + pointer.count]) == pointer)
    }

    @Test(arguments: MachineType.allCases)
    func populatedAndDefaultLayouts(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        for banks in [nil, [small, 0, 0, 0]] as [[Int]?] {
            var bus = try NeXTBus(rom: Data(screenROM(pixelsPerWord: board.isColor ? 2 : 16)), machine: board,
                                  screen: .hd, ramBankMegabytes: banks)
            let initial = bus.extendKernelVideoMemory()
            #expect(!initial)
            try load(&bus, at: 4090)
            if banks == nil { try load(&bus, at: 0x20_0000 + 100) }
            try check(&bus, at: 4090, turbo: board.isTurbo)
            if banks == nil {
                #expect(try bus.readByte(at: NeXTBus.ramBase + 0x20_0000 + 100 + UInt32(board.isTurbo ? 1 : 13))
                        == pointer[board.isTurbo ? 1 : 13])
            }
        }
    }
}
