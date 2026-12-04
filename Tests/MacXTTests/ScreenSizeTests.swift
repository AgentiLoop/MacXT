import Foundation
import Testing
import zlib
@testable import MacXT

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

    // A ROM without such a function is refused, and so is a machine that is not a turbo one.
    var plain = [UInt8](repeating: 0, count: 128 * 1024)
    plain.replaceSubrange(0..<8, with: [4, 1, 0, 0, 1, 0, 0, 0x1E])
    #expect(throws: MachineError.self) { try NeXTBus.describingScreen(.hd, rom: plain, turbo: true) }
    #expect(throws: MachineError.self) { try NeXTBus(rom: Data(original), machine: .colorStation, screen: .hd) }
}

@Test(arguments: [MachineType.colorStationTurbo, .cubeTurbo]) func turboMachineWithAnHDScreen(machine: MachineType) throws {
    var bus = try NeXTBus(rom: Data(screenROM(pixelsPerWord: machine.isColor ? 2 : 16)), machine: machine, screen: .hd)
    var standard = try NeXTBus(rom: Data(screenROM()), machine: machine)
    // The display counts NeXTSTEP reads its screen size from, whatever timing is written.
    #expect(try standard.readLong(at: 0x0220_0088) & 0xFFF == 280 && standard.readLong(at: 0x0220_008C) & 0xFFF == 832)
    #expect(try bus.readLong(at: 0x0220_0088) & 0xFFF == 480 && bus.readLong(at: 0x0220_008C) & 0xFFF == 1080)
    try bus.writeLong(0x3104_8118, at: 0x0220_0088)
    try bus.writeLong(0x1043_0340, at: 0x0220_008C)
    bus.resetDevices()
    #expect(try bus.readLong(at: 0x0220_0088) == 0x3104_81E0 && bus.readLong(at: 0x0220_008C) == 0x1043_0438)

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
    bus.extendKernelVideoMemory()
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

@Test func screenSizesHaveTheirMenuAndOptionNames() {
    #expect(ScreenSize.all == [.standard, .hd])
    #expect(ScreenSize.all.map(\.name) == ["1120 × 832", "1920 × 1080"])
    #expect(ScreenSize.all.map(\.option) == ["1120x832", "1920x1080"])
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
