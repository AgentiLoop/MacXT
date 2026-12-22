import GuestScreen
import I860
import NeXTdimension
import PVBlock
import SCSITargetKit
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

// A NeXTdimension board with a bigger screen than NeXT's: its memory, and what is
// changed in NeXT's software for it (ScreenSize.swift).

private func hostROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x60, 0xFE, 0x4E, 0x71]) // BRA.S to itself
    return rom
}

/// An EEPROM image whose reset code at $FFFFFF00 is `program`, least significant byte
/// first as the i860 fetches it in CS8 mode.
private func boardROM(_ program: [UInt32] = []) -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    for (index, word) in program.enumerated() {
        for byte in 0..<4 { rom[0x1FF00 + index * 4 + byte] = UInt8(truncatingIfNeeded: word >> UInt32(byte * 8)) }
    }
    return rom
}

// The five instructions of NeXTSTEP 3.3's i860 kernel that have video memory's extent
// and rows built in, and what they are for a 1920 by 1080 screen (16 MiB of video memory).
private let kernelInstructions: [(address: UInt32, original: UInt32, wide: UInt32)] = [
    (0xF800_2D38, 0xEC15_0040, 0xEC15_0100), (0xF800_2D60, 0xEC13_0040, 0xEC13_0100),
    (0xF800_2E94, 0xE415_1200, 0xE415_1E00),
    (0xF800_8D34, 0xE41C_0480, 0xE41C_0780), (0xF800_8F08, 0xE410_0480, 0xE410_0780),
]

// The i860 fetches the instruction at an address from the long beside it.
private func load(_ words: [UInt32], into board: inout DimensionBoard) {
    for (entry, word) in zip(kernelInstructions, words) { board.writeLong(word, at: entry.address ^ 4) }
}

private func instructions(of board: inout DimensionBoard) -> [UInt32] {
    kernelInstructions.map { board.longRead(at: $0.address ^ 4) }
}

@Test func boardWithABiggerScreenHasMoreVideoAndMainMemory() {
    #expect(DimensionBoard.rowPixels(.standard) == 1152 && DimensionBoard.videoMemoryBytes(.standard) == 4 << 20)
    #expect(DimensionBoard.rowPixels(.hd) == 1920 && DimensionBoard.videoMemoryBytes(.hd) == 16 << 20)
    #expect(DimensionBoard.videoMemoryBytes(.wide1280) == 16 << 20 && DimensionBoard.videoMemoryBytes(.mid1280) == 16 << 20)
    #expect(DimensionBoard.videoMemoryBytes(.hd1088) == 16 << 20 && DimensionBoard.banks(.hd1088) == [16, 16, 16, 16])
    #expect(DimensionBoard.banks(.wide1280) == [16, 16, 16, 16] && DimensionBoard.banks(.mid1280) == [16, 16, 16, 16])
    #expect(DimensionBoard.banks(.standard) == [16, 16, 0, 0] && DimensionBoard.banks(.hd) == [16, 16, 16, 16])
    // A row that would not fit a power of two goes into the next one.
    #expect(DimensionBoard.videoMemoryBytes(ScreenSize(width: 2048, height: 1024)) == 16 << 20)

    var standard = DimensionBoard(rom: boardROM())
    #expect(standard.screen == .standard && standard.rowPixels == 1152 && standard.vramBytes == 4 << 20)
    var wide = DimensionBoard(rom: boardROM(), screen: .hd)
    #expect(wide.screen == .hd && wide.rowPixels == 1920 && wide.vramBytes == 16 << 20 && wide.vram.count == 16 << 20)
    // The last pixel of the last row, 1920 pixels a row.
    let last = UInt32((1079 * 1920 + 1919) * 4)
    #expect(last > 4 << 20)
    for index in 0..<2 {
        index == 0 ? standard.writeLong(0x1122_3344, at: 0xFE00_0000 + last) : wide.writeLong(0x1122_3344, at: 0xFE00_0000 + last)
    }
    // NeXT's 4 MiB repeat; 16 MiB hold the pixel where it is and never repeat inside the window.
    #expect(standard.longRead(at: 0xFE00_0000 + last - (4 << 20)) == 0x1122_3344)
    #expect(wide.longRead(at: 0xFE00_0000 + last - (4 << 20)) == 0 && wide.longRead(at: 0xFE00_0000 + last) == 0x1122_3344)
    #expect(wide.readWord(at: 0xFE00_0002 + last) == 0x3344)
    wide.writeByte(0x99, at: 0xFE7F_FFFF)
    #expect(wide.readByte(at: 0xFE7F_FFFF) == 0x99 && wide.readByte(at: 0xFEFF_FFFF) == 0 && wide.vramWrites == 2)

    // The picture: the screen's width of each row, opaque.
    wide.writeLong(0x0A0B_0C00, at: 0xFE00_0000 + UInt32(1920 * 4))
    let picture = DimensionBoard.rgba(vram: wide.vram, enabled: true, screen: .hd)
    #expect(picture.count == 1920 * 1080 * 4)
    #expect(Array(picture[1920 * 4..<1920 * 4 + 4]) == [0x0A, 0x0B, 0x0C, 0xFF] && Array(picture.suffix(4)) == [0x11, 0x22, 0x33, 0xFF])
    #expect(DimensionBoard.rgba(vram: wide.vram, enabled: false, screen: .hd).suffix(4) == [0, 0, 0, 0xFF])
    #expect(DimensionBoard.rgba(vram: standard.vram, enabled: true).count == 1120 * 832 * 4)
}

@Test func kernelOfTheBoardIsGivenItsVideoMemory() {
    var wide = DimensionBoard(rom: boardROM(), screen: .hd)
    load(kernelInstructions.map(\.original), into: &wide)
    let given = wide.describeScreenToKernel()
    #expect(given && instructions(of: &wide) == kernelInstructions.map(\.wide))
    // Nothing is left to find a second time.
    let again = wide.describeScreenToKernel()
    #expect(!again && instructions(of: &wide) == kernelInstructions.map(\.wide))

    // A kernel that lacks one of the instructions, or has one twice, is left as it is.
    var lacking = DimensionBoard(rom: boardROM(), screen: .hd)
    load(kernelInstructions.map(\.original).dropLast() + [0xA000_0000], into: &lacking)
    let incomplete = lacking.describeScreenToKernel()
    #expect(!incomplete && instructions(of: &lacking) == kernelInstructions.map(\.original).dropLast() + [0xA000_0000])
    var doubled = DimensionBoard(rom: boardROM(), screen: .hd)
    load(kernelInstructions.map(\.original), into: &doubled)
    doubled.writeLong(0xE415_1200, at: 0xF808_0000)
    let ambiguous = doubled.describeScreenToKernel()
    #expect(!ambiguous && instructions(of: &doubled) == kernelInstructions.map(\.original))
    // Data that looks like one of them, away from the kernel's megabyte, does not count.
    var data = DimensionBoard(rom: boardROM(), screen: .hd)
    load(kernelInstructions.map(\.original), into: &data)
    data.writeLong(0xE415_1200, at: 0xF810_0000)
    let withData = data.describeScreenToKernel()
    #expect(withData && data.longRead(at: 0xF810_0000) == 0xE415_1200)
}

// st.c r0,dirbase: the i860 leaves the boot ROM's CS8 mode, as NeXT's kernel does first.
private let leaveCS8: UInt32 = 0x0E << 26 | 2 << 21

@Test func kernelIsGivenTheScreenWhenTheBoardsProcessorStartsIt() throws {
    let machine = try NeXTMachine(rom: hostROM(), model: .m68040, dimensionROM: boardROM([leaveCS8]), dimensionScreen: .hd)
    #expect((try #require(machine.bus.dimension)).board.screen == .hd && machine.bus.screen == .standard)
    // The host loads the kernel through board space, then lets the processor go.
    for entry in kernelInstructions { try machine.bus.writeLong(entry.original, at: entry.address & 0x0FFF_FFFF ^ 4 | 0x2000_0000) }
    try machine.run(instructions: 2000)
    let started = try #require(machine.bus.dimension)
    #expect(started.cpu[.dirbase] & 0x80 == 0 && !started.kernelRefusesScreen)
    #expect(try kernelInstructions.map { try machine.bus.longRead(at: $0.address & 0x0FFF_FFFF ^ 4 | 0x2000_0000) } == kernelInstructions.map(\.wide))
    // A board reset by the host is given the screen again by the kernel loaded then.
    try machine.bus.writeLong(0x1001, at: 0x2F80_0000)
    for entry in kernelInstructions { try machine.bus.writeLong(entry.original, at: entry.address & 0x0FFF_FFFF ^ 4 | 0x2000_0000) }
    try machine.run(instructions: 2000)
    #expect(try machine.bus.longRead(at: 0x2800_2E90) == 0xE415_1E00)

    // NeXT's own screen changes nothing in the kernel.
    let standard = try NeXTMachine(rom: hostROM(), model: .m68040, dimensionROM: boardROM([leaveCS8]))
    for entry in kernelInstructions { try standard.bus.writeLong(entry.original, at: entry.address & 0x0FFF_FFFF ^ 4 | 0x2000_0000) }
    try standard.run(instructions: 2000)
    #expect(try standard.bus.longRead(at: 0x2800_2E90) == 0xE415_1200)
}

@Test func machineStopsWhenTheBoardsKernelIsNotOneItKnows() throws {
    let machine = try NeXTMachine(rom: hostROM(), model: .m68040, dimensionROM: boardROM([leaveCS8]), dimensionScreen: .hd)
    do {
        try machine.run(instructions: 2000)
        Issue.record("the machine ran on")
    } catch {
        #expect("\(error)" == "\(MachineError.dimensionScreenUnsupported)")
    }
    // While the processor is in the boot ROM there is no kernel to look at.
    let waiting = try NeXTMachine(rom: hostROM(), model: .m68040,
                                  dimensionROM: boardROM([0x1A << 26 | 0x03FF_FFFF, 0xA000_0000]), dimensionScreen: .hd)
    try waiting.run(instructions: 2000)
    let waitingBoard = try #require(waiting.bus.dimension)
    #expect(waitingBoard.cpu[.dirbase] & 0x80 != 0 && !waitingBoard.kernelRefusesScreen)
}

@Test func driverOfTheBoardRegistersItsScreen() throws {
    // PEA 832; PEA 1120; CLR.L -(SP); MOVE.L D2,-(SP); MOVE.L A2,-(SP)
    let registration: [UInt8] = [0x48, 0x78, 0x03, 0x40, 0x48, 0x78, 0x04, 0x60, 0x42, 0xA7, 0x2F, 0x02, 0x2F, 0x0A]
    var image = Data(repeating: 0x4E, count: 4096)
    image.replaceSubrange(0x67C..<0x67C + registration.count, with: registration)
    image.replaceSubrange(0x900..<0x908, with: registration.prefix(8)) // the two sizes without what follows
    // OPENSTEP 4.2's driver: ...; CLR.L -(SP); MOVEA.W D2,A1; MOVE.L A1,-(SP); MOVE.L A2,-(SP)
    let openStep: [UInt8] = registration.prefix(10) + [0x32, 0x42, 0x2F, 0x09, 0x2F, 0x0A]
    image.replaceSubrange(0xA00..<0xA00 + openStep.count, with: openStep)
    var expected = image
    expected.replaceSubrange(0x67C..<0x684, with: [0x48, 0x78, 0x04, 0x38, 0x48, 0x78, 0x07, 0x80])
    expected.replaceSubrange(0xA00..<0xA08, with: [0x48, 0x78, 0x04, 0x38, 0x48, 0x78, 0x07, 0x80])

    var data = image
    DimensionBoard.describingScreen(.hd, inDriver: &data)
    #expect(data == expected)
    // It works on a part of a larger buffer too.
    var part = image[0x600..<0x700]
    DimensionBoard.describingScreen(.hd, inDriver: &part)
    #expect(part == expected[0x600..<0x700])

    // Read from a disk of a machine whose board has the bigger screen.
    func read(_ target: inout SCSITarget, block: Int, count: Int) -> Data {
        target.execute([0x28, 0, 0, 0, 0, UInt8(block), 0, 0, UInt8(count), 0]).data
    }
    var plain = try SCSITarget(image: image, medium: .disk)
    #expect(read(&plain, block: 0, count: 8) == image)
    var disk = try SCSITarget(image: image, medium: .disk)
    disk.transformRead = { DimensionBoard.describingScreen(.hd, inDriver: &$0) }
    #expect(read(&disk, block: 0, count: 8) == expected && read(&disk, block: 3, count: 1) == expected[0x600..<0x800])

    let machine = try NeXTMachine(rom: hostROM(), model: .m68040, scsiTargets: [0: plain, 3: plain],
                                  dimensionROM: boardROM(), dimensionScreen: .hd)
    for id in [0, 3] {
        var target = try #require(machine.bus[scsiTarget: id])
        #expect(read(&target, block: 0, count: 8) == expected)
        #expect(read(&target, block: 3, count: 1) == expected[0x600..<0x800])
    }
    let standard = try NeXTMachine(rom: hostROM(), model: .m68040, scsiTargets: [0: plain], dimensionROM: boardROM())
    var standardTarget = try #require(standard.bus[scsiTarget: 0])
    #expect(read(&standardTarget, block: 0, count: 8) == image)
    // Without the board the size is nobody's.
    let alone = try NeXTMachine(rom: hostROM(), model: .m68040, scsiTargets: [0: plain], dimensionScreen: .hd)
    var aloneTarget = try #require(alone.bus[scsiTarget: 0])
    #expect(read(&aloneTarget, block: 0, count: 8) == image && alone.bus.dimension == nil)

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-dimension-\(UUID().uuidString).img")
    try image.write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    for (rom, screen) in [(Optional(boardROM()), ScreenSize.hd), (boardROM(), .standard), (nil, .hd)] {
        var bus = try NeXTBus(rom: hostROM(), dimensionROM: rom, dimensionScreen: screen)
        bus.pvBlock = try PVBlockDevice(url: url)
        let base = PVBlockDevice.base
        let destination = NeXTBus.ramBase + 4096
        let wanted = rom != nil && screen == .hd ? expected : image
        for _ in 0..<2 {
            for (block, count) in [(0, 8), (3, 1), (5, 1)] {
                bus.ram.replaceSubrange(4095..<8193, with: repeatElement(UInt8(0xA5), count: 4098))
                try bus.writeLong(UInt32(block), at: base + 24)
                try bus.writeLong(destination, at: base + 28)
                try bus.writeLong(UInt32(count * 512), at: base + 32)
                let writes = bus.memoryWrites
                try bus.writeLong(1, at: base + 36)
                #expect(bus.pvBlock?.status == .ok && bus.pvBlock?.completed == UInt32(count * 512))
                #expect(Data(bus.ram[4096..<4096 + count * 512]) == wanted[block * 512..<(block + count) * 512])
                #expect(bus.ram[4095] == 0xA5 && bus.ram[4096 + count * 512] == 0xA5)
                #expect(bus.memoryWrites == writes + 1)
            }
            bus.resetDevices()
        }
        #expect(try Data(contentsOf: url) == image)
    }
}

// Legacy model choices both select XP, including after host and machine resets.
@Test func boardsProcessorIsXPForEveryLegacyModelChoice() throws {
    for model in [I860Model.n10, .n11] {
        let machine = try NeXTMachine(rom: hostROM(), model: .m68040, dimensionROM: boardROM([leaveCS8]))
        machine.bus.dimension?.cpu.reset(model: model)
        try machine.run(instructions: 2000)
        var board = try #require(machine.bus.dimension)
        #expect(board.cpu.model == .n11 && board.cpu[.epsr] & 0xFF == 2)
        #expect(board.instructionsPerMicrosecond == 25)
        try machine.bus.writeLong(0x1001, at: 0x2F80_0000)   // the host resets the board
        try machine.run(instructions: 2000)
        try machine.reset()                                   // the Reset button
        board = try #require(machine.bus.dimension)
        #expect(board.cpu.model == .n11 && board.cpu[.epsr] & 0xFF == 2)
        #expect(board.instructionsPerMicrosecond == 25)
    }
}
