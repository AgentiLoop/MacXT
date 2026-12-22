import GuestScreen
import NeXTdimension
import SCSITargetKit
import CoreGraphics
import Foundation
import i860Xp
import Testing
import Vision
@testable import MacXTCore
@testable import MacXTMachine

// Expected behaviour of the NeXTdimension board's memory, devices, ROM, NBIC and the
// NextBus around it.

private func hostROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x60, 0xFE, 0x4E, 0x71]) // BRA.S to itself
    return rom
}

/// An EEPROM image whose reset code at $FFFFFF00 is `program`, least significant byte
/// first as the i860 fetches it in CS8 mode, and whose other bytes are their offset.
private func boardROM(_ program: [UInt32] = []) -> Data {
    var rom = Data((0..<128 * 1024).map { UInt8(truncatingIfNeeded: $0) })
    for (index, word) in program.enumerated() {
        for byte in 0..<4 { rom[0x1FF00 + index * 4 + byte] = UInt8(truncatingIfNeeded: word >> UInt32(byte * 8)) }
    }
    return rom
}

// i860 encodings used below.
private let nop: UInt32 = 0xA000_0000
private func orh(_ value: UInt32, _ src: UInt32, _ dest: UInt32) -> UInt32 { 0x3B << 26 | src << 21 | dest << 16 | value }
private func or(_ value: UInt32, _ src: UInt32, _ dest: UInt32) -> UInt32 { 0x39 << 26 | src << 21 | dest << 16 | value }
private func loadLong(_ offset: UInt32, _ base: UInt32, _ dest: UInt32) -> UInt32 { 0x05 << 26 | base << 21 | dest << 16 | offset | 1 }
private func storeLong(_ src: UInt32, _ offset: UInt32, _ base: UInt32) -> UInt32 {
    0x07 << 26 | base << 21 | (offset >> 11) << 16 | src << 11 | offset & 0x7FF | 1
}
private func storeControl(_ src: UInt32, _ register: UInt32) -> UInt32 { 0x0E << 26 | register << 21 | src << 11 }
private func branch(_ offset: Int32) -> UInt32 { 0x1A << 26 | UInt32(bitPattern: offset) & 0x03FF_FFFF }

// The board by itself (memory map, ROM, control registers, blanking, data path, slot chip, time)
// is tested in its own package: Packages/MacXTDimension/NeXTdimension/Tests.

@Test func hostReachesTheBoardInSlotTwo() throws {
    var bus = try NeXTBus(rom: hostROM(), dimensionROM: boardROM())
    // Board space $2xxxxxxx and slot space $F2xxxxxx (the last 16 MiB of the board).
    try bus.writeLong(0xDEAD_BEEF, at: 0x2800_1000)
    let dimension = try #require(bus.dimension)
    #expect(dimension.board.longRead(at: 0xF800_1000) == 0xDEAD_BEEF)
    #expect(try bus.readWord(at: 0x2800_1002) == 0xBEEF && bus.readByte(at: 0x2800_1001) == 0xAD)
    try bus.writeWord(0x1234, at: 0x2E00_0000)
    try bus.writeByte(0x56, at: 0x2E00_0002)
    #expect(try bus.longRead(at: 0x2E00_0000) == 0x1234_5600)
    #expect(try bus.longRead(at: 0x2F80_0030) == 0x12 && bus.longRead(at: 0xF280_0030) == 0x12)
    // The ROM is the i860's alone: the host reads nothing there.
    #expect(try bus.readByte(at: 0xF2F0_0004) == 0 && bus.longRead(at: 0x2FF0_0008) == 0)
    // The board's interface chip takes the last 24 bytes of slot space: the ID register a
    // byte to a long word, the Interrupt register, the Interrupt Mask register.
    #expect(try bus.longRead(at: 0xF2FF_FFF0) == 0xC000_0000 && bus.longRead(at: 0xF2FF_FFFC) == 0x0100_0000)
    #expect(try bus.longRead(at: 0xF2FF_FFE0) == 0 && bus.longRead(at: 0xF2FF_FFE8) == 0)
    try bus.writeByte(0xFF, at: 0xF2FF_FFE8)       // read only: taken, nothing changes
    try bus.writeByte(0, at: 0xF2FF_FFF0)
    #expect(try bus.longRead(at: 0xF2FF_FFF0) == 0xC000_0000 && bus.longRead(at: 0xF2FF_FFE8) == 0)
    // The other slots stay empty, and the host's own slot is unchanged.
    #expect(throws: NeXTBusError(address: 0xF4FF_FFF0, write: false)) { try bus.readByte(at: 0xF4FF_FFF0) }
    #expect(throws: NeXTBusError(address: 0x4800_0000, write: false)) { try bus.readByte(at: 0x4800_0000) }
    #expect(try bus.readByte(at: 0xF0FF_FFE8) == 0)
    // The board's interrupt is the host's remote interrupt, level 5.
    try bus.writeLong(.max, at: 0x0200_7800)
    try bus.writeLong(1, at: 0x2F80_0010)
    #expect(bus.needsAttention)
    bus.syncSlotInterrupt()
    #expect(bus.interruptLevel == 0)
    #expect(try bus.readByte(at: 0xF2FF_FFE8) == 0x80)
    try bus.writeLong(0x8000_0000, at: 0xF2FF_FFEC)
    bus.syncSlotInterrupt()
    #expect(bus.interruptLevel == 5)
    #expect(try bus.longRead(at: 0x0200_7000) == 0x0001_0000)
    try bus.writeLong(0, at: 0x2F80_0010)
    bus.syncSlotInterrupt()
    #expect(bus.interruptLevel == 0)
}

@Test func boardNeedsACube() throws {
    #expect(throws: MachineError.self) { _ = try NeXTBus(rom: hostROM(), machine: .colorStation, dimensionROM: boardROM()) }

    var plain = try NeXTBus(rom: hostROM())
    #expect(plain.dimension == nil)
    #expect(throws: NeXTBusError(address: 0xF2FF_FFF0, write: false)) { try plain.readByte(at: 0xF2FF_FFF0) }
    #expect(throws: NeXTBusError(address: 0x2800_0000, write: false)) { try plain.readByte(at: 0x2800_0000) }
}

@Test func i860RunsItsBootROMBesideTheHost() throws {
    // The reset code switches to most-significant-byte-first data, stores the slot ID
    // and a constant in main memory, raises the interrupt to the host and waits.
    let program: [UInt32] = [
        orh(0x0080, 0, 16), storeControl(16, 5),        // epsr: BE
        orh(0xFF80, 0, 17), loadLong(0x30, 17, 18),     // r18 = slot ID register
        orh(0xF800, 0, 19), storeLong(18, 0, 19),       // main memory at $F8000000
        or(0x1234, 0, 20), storeLong(20, 4, 19),
        or(1, 0, 21), storeLong(21, 0x10, 17),          // csr1 = 1
        branch(-1), nop,                                // wait here
    ]
    let machine = try NeXTMachine(rom: hostROM(), model: .m68040, dimensionROM: boardROM(program))
    try machine.bus.writeLong(.max, at: 0x0200_7800)
    try machine.bus.writeLong(0x8000_0000, at: 0xF2FF_FFEC)
    try machine.run(instructions: 2000)
    #expect(try machine.bus.longRead(at: 0x2800_0000) == 0x12 && machine.bus.longRead(at: 0x2800_0004) == 0x1234)
    let started = try #require(machine.bus.dimension)
    #expect(started.cpu.bigEndian && started.cpu.pc & ~7 == 0xFFFF_FF28)
    #expect(machine.bus.interruptLevel == 5)
    // The host resets the i860 through CSR0: it starts over in CS8 mode.
    try machine.bus.writeLong(0, at: 0x2F80_0010)
    try machine.bus.writeLong(0x1001, at: 0x2F80_0000)
    #expect((try #require(machine.bus.dimension)).board.resetRequested)
    try machine.run(instructions: 1)
    let reset = try #require(machine.bus.dimension)
    #expect(!reset.board.resetRequested && reset.cpu.executed < 64)
    try machine.run(instructions: 2000)
    #expect(machine.bus.interruptLevel == 5)
}

@Test func boardPicture() {
    var vram = [UInt8](repeating: 0, count: 4 << 20)
    // Rows of 1152 pixels, red first; the last 32 of a row are not shown.
    vram.replaceSubrange(0..<8, with: [0xFF, 0x80, 0x40, 0x00, 1, 2, 3, 4])
    let second = 1152 * 4
    vram.replaceSubrange(second - 4..<second + 4, with: [9, 9, 9, 9, 0x10, 0x20, 0x30, 0x40])
    let picture = DimensionBoard.rgba(vram: vram, enabled: true)
    #expect(picture.count == 1120 * 832 * 4)
    #expect(Array(picture[0..<8]) == [0xFF, 0x80, 0x40, 0xFF, 1, 2, 3, 0xFF])
    #expect(Array(picture[1120 * 4..<1120 * 4 + 4]) == [0x10, 0x20, 0x30, 0xFF])
    #expect(Array(picture[1119 * 4..<1120 * 4]) == [0, 0, 0, 0xFF])
    let blank = DimensionBoard.rgba(vram: vram, enabled: false)
    #expect(Array(blank[0..<4]) == [0, 0, 0, 0xFF])
}

/// Text recognised on the board's screen, top line first.
func boardScreenText(_ machine: NeXTMachine, savingTo path: String?) throws -> [String] {
    let board = try #require(machine.bus.dimension).board
    let pixels = DimensionBoard.rgba(vram: board.vram, enabled: board.displayEnabled, screen: board.screen)
    let provider = try #require(CGDataProvider(data: Data(pixels) as CFData))
    let image = try #require(CGImage(
        width: board.screen.width, height: board.screen.height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: board.screen.width * 4, space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    if let path, let file = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil) {
        CGImageDestinationAddImage(file, image, nil)
        CGImageDestinationFinalize(file)
    }
    let request = VNRecognizeTextRequest()
    request.usesLanguageCorrection = false
    try VNImageRequestHandler(cgImage: image).perform([request])
    return (request.results ?? []).sorted { $0.boundingBox.maxY > $1.boundingBox.maxY }
        .compactMap { $0.topCandidates(1).first?.string }
}

/// Opt-in: boots an installed NeXTSTEP 3.3 hard disk on a NeXTcube with the board, and
/// expects the Workspace on the board's screen. MACXT_DIAG_ROM is the Rev 2.5 v66 ROM,
/// MACXT_DIMENSION_ROM the board's EEPROM image and MACXT_BOOT_DISK the hard disk image,
/// which is copied first so that the original is not written to. Run it in a release
/// build (`swift test -c release -Xswiftc -enable-testing`): about a minute.
/// MACXT_BOOT_SCREEN names a PNG file to receive the board's final picture.
/// MACXT_DIMENSION_SCREEN=1920x1080 gives the board that screen instead of NeXT's.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DIMENSION_ROM"] != nil
               && ProcessInfo.processInfo.environment["MACXT_BOOT_DISK"] != nil))
func dimensionBootsToTheWorkspace() throws {
    let env = ProcessInfo.processInfo.environment
    let rom = try Data(contentsOf: URL(fileURLWithPath: #require(env["MACXT_DIAG_ROM"])))
    let boardROM = try Data(contentsOf: URL(fileURLWithPath: #require(env["MACXT_DIMENSION_ROM"])))
    let disk = FileManager.default.temporaryDirectory.appendingPathComponent("macxt-\(UUID().uuidString).img")
    try FileManager.default.copyItem(at: URL(fileURLWithPath: #require(env["MACXT_BOOT_DISK"])), to: disk)
    defer { try? FileManager.default.removeItem(at: disk) }
    var target = try SCSITarget(writableDisk: disk)
    target.clockTime = Int(Date().timeIntervalSince1970)
    let size = try env["MACXT_DIMENSION_SCREEN"].map { name in try #require(ScreenSize.all.first { $0.option == name }) } ?? .standard
    let machine = try NeXTMachine(rom: rom, model: .m68040, scsiTargets: [0: target], dimensionROM: boardROM,
                                  dimensionScreen: size)

    var failure: String?
    var screen = [String]()
    // The File Viewer appeared after about 400 million instructions when this was written,
    // and after 800 million on a disk that NeXTSTEP checks and restarts for first.
    while machine.instructions < 1_200_000_000, failure == nil {
        let end = machine.instructions + 20_000_000
        while machine.instructions < end, failure == nil {
            let before = machine.instructions
            do { try machine.run(instructions: 10_000, skippingIdle: true) } catch { failure = "\(error)" }
            if machine.instructions == before && failure == nil { failure = "CPU stopped" }
        }
        guard machine.instructions >= 300_000_000 else { continue }
        screen = try boardScreenText(machine, savingTo: nil)
        if screen.contains(where: { $0.contains("File Viewer") }) { break }
    }
    screen = try boardScreenText(machine, savingTo: env["MACXT_BOOT_SCREEN"])
    let board = try #require(machine.bus.dimension)
    // All the colors, and those of the dock: the top of the screen's 64 columns at the right.
    var colors = Set<UInt32>(), dock = Set<UInt32>()
    board.board.vram.withUnsafeBytes { bytes in
        for y in 0..<size.height {
            for x in 0..<size.width {
                let color = bytes.loadUnaligned(fromByteOffset: (y * board.board.rowPixels + x) * 4, as: UInt32.self) & 0x00FF_FFFF
                colors.insert(color)
                if x >= size.width - 64 && y < 192 { dock.insert(color) }
            }
        }
    }
    let log = guestKernelLog(machine)
    print("Dimension boot: \(machine.instructions) instructions, failure=\(failure ?? "none"); i860 executed \(board.cpu.executed), "
          + "passed over \(board.idleInstructions), pc=$\(String(board.cpu.pc, radix: 16)); \(colors.count) colors, \(dock.count) in the dock")
    print("---- kernel log (end) ----\n\(log.suffix(600))\n---- board screen ----\n\(screen.joined(separator: "\n"))")
    #expect(failure == nil)
    // The i860 runs NeXT's kernel: out of the boot ROM's CS8 mode, with paging on.
    #expect(board.cpu[.dirbase] & 0x81 == 0x01)
    #expect(board.board.displayEnabled)
    #expect(log.contains("NeXTdimension server running") && !log.contains("NeXTdimension Trap"))
    #expect(screen.contains { $0.contains("File Viewer") })
    #expect(colors.count > 256) // more than a 12-bit display's desktop shows
    #expect(board.board.screen == size && dock.count > 64) // the dock is at the right edge of a screen of that size
}

@Test func emulatorPublishesTheBoardsPicture() throws {
    // The host's program writes one pixel of the board's video memory through board
    // space, turns the display on in the memory controller, and waits.
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    let program: [UInt8] = [
        0x23, 0xFC, 0x11, 0x22, 0x33, 0x44, 0x2E, 0x00, 0x00, 0x00, // MOVE.L #$11223344,$2E000000
        0x23, 0xFC, 0x00, 0x00, 0x00, 0x01, 0x2F, 0x80, 0x20, 0x00, // MOVE.L #1,$2F802000
        0x60, 0xFE,                                                 // BRA.S to itself
    ]
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    let emulator = Emulator(machine: try NeXTMachine(rom: rom, model: .m68040, dimensionROM: boardROM([branch(-1), nop])))
    #expect(emulator.latest().dimension?.count == 1152 * 832 * 4 && !emulator.latest().dimensionIsLatest)
    emulator.start()
    defer { emulator.stop() }
    let deadline = Date().addingTimeInterval(20)
    while !(emulator.latest().dimensionEnabled && emulator.latest().dimensionIsLatest), Date() < deadline { Thread.sleep(forTimeInterval: 0.005) }
    let snapshot = emulator.latest()
    #expect(snapshot.failure == nil && snapshot.dimensionEnabled && snapshot.dimensionIsLatest && snapshot.frame >= 1)
    let picture = DimensionBoard.rgba(vram: try #require(snapshot.dimension), enabled: snapshot.dimensionEnabled)
    #expect(Array(picture[0..<8]) == [0x11, 0x22, 0x33, 0xFF, 0, 0, 0, 0xFF])
    // A machine without the board has no such picture.
    #expect(Emulator(machine: try NeXTMachine(rom: rom, model: .m68040)).latest().dimension == nil)
}
