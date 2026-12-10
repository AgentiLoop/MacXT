import Foundation
import Testing
@testable import MacXT

private func colorROM() -> Data {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x102, with: [0x4E, 0x70])
    return rom
}

// Brooktree 1991 databook, Bt463 MPU interface, pp. 4-281–4-282.
@Test func bt463AddressCyclesAndPaletteBoundary() {
    var chip = Bt463()
    func address(_ chip: inout Bt463, _ value: Int) {
        chip.writeByte(UInt8(truncatingIfNeeded: value), register: 0)
        chip.writeByte(UInt8(truncatingIfNeeded: value >> 8), register: 1)
    }
    address(&chip, 0x20F)
    for byte: UInt8 in [1, 2, 3, 4, 5, 6] { chip.writeByte(byte, register: 3) }
    #expect(chip.readByte(0) == 0x11 && chip.readByte(1) == 2)
    address(&chip, 0x20F)
    #expect((0..<3).map { _ in chip.readByte(3) } == [1, 2, 3])
    #expect((0..<3).map { _ in chip.readByte(3) } == [0, 0, 0])
    address(&chip, 0xFFF)
    for _ in 0..<3 { chip.writeByte(0xFF, register: 3) }
    #expect(chip.readByte(0) == 0 && chip.readByte(1) == 0)
    address(&chip, 0)
    for byte: UInt8 in [11, 22, 33] { chip.writeByte(byte, register: 3) }
    address(&chip, 0)
    #expect(chip.readByte(3) == 11)
    #expect(chip.readByte(1) == 0) // Address reads restart the RGB sequence.
    #expect((0..<3).map { _ in chip.readByte(3) } == [11, 22, 33])
    chip.writeByte(0xF2, register: 1)
    #expect(chip.readByte(1) == 2) // Only twelve address bits exist.
}

@Test func bt463CursorAndWindowTransactions() {
    var chip = Bt463()
    func address(_ chip: inout Bt463, _ value: Int) {
        chip.writeByte(UInt8(truncatingIfNeeded: value), register: 0)
        chip.writeByte(UInt8(value >> 8), register: 1)
    }
    address(&chip, 0x100)
    for byte: UInt8 in [1, 2, 3, 4, 5, 6] { chip.writeByte(byte, register: 2) }
    #expect(chip.readByte(0) == 2 && chip.readByte(1) == 1)
    address(&chip, 0x100)
    #expect((0..<6).map { _ in chip.readByte(2) } == [1, 2, 3, 4, 5, 6])
    address(&chip, 0x30F)
    for byte: UInt8 in [0xAB, 0xCD, 0xEF] { chip.writeByte(byte, register: 2) }
    #expect(chip.readByte(0) == 0x10 && chip.readByte(1) == 3)
    address(&chip, 0x30F)
    chip.writeByte(0x12, register: 2)
    chip.writeByte(0x34, register: 2)
    address(&chip, 0x30F) // An interrupted write must not replace the entry.
    #expect((0..<3).map { _ in chip.readByte(2) } == [0xAB, 0xCD, 0xEF])
}

@Test func colorStationIdentityAndMemoryMap() throws {
    var bus = try NeXTBus(rom: colorROM(), machine: .colorStation)
    var cube = try NeXTBus(rom: colorROM())
    #expect(try bus.readLong(at: 0x0200_C000) == 0x0001_3052)
    #expect(try cube.readLong(at: 0x0200_C000) == 0x0001_2052)

    // Four 8 MiB banks: 32 MiB of RAM, nothing above it.
    try bus.writeByte(0x5A, at: 0x05FF_FFFF)
    #expect(try bus.readByte(at: 0x05FF_FFFF) == 0x5A)
    #expect(bus.ram.count == 32 * 1024 * 1024)
    #expect(throws: NeXTBusError(address: 0x0600_0000, write: false)) { try bus.readByte(at: 0x0600_0000) }
    #expect(throws: NeXTBusError(address: 0x0600_0000, write: true)) { try bus.writeByte(0, at: 0x0600_0000) }

    // 2 MiB of video memory repeating through $2CFFFFFF.
    try bus.writeWord(0xF0A0, at: 0x2C00_0000)
    try bus.writeByte(0x77, at: 0x2C1F_FFFF)
    #expect(try bus.readWord(at: 0x2C20_0000) == 0xF0A0)
    #expect(try bus.readByte(at: 0x2CFF_FFFF) == 0x77)
    #expect(bus.video.count == 2 * 1024 * 1024 && bus.video[0] == 0xF0)

    // No monochrome video memory, write-function aliases, NBIC or NextBus.
    for address: UInt32 in [0x0B00_0000, 0x0C00_0000, 0x1000_0000, 0x0202_0000, 0x2D00_0000, 0xF0FF_FFE8] {
        #expect(throws: NeXTBusError(address: address, write: false)) { try bus.readByte(at: address) }
        #expect(throws: NeXTBusError(address: address, write: true)) { try bus.writeByte(0, at: address) }
    }
    // The cube has neither the color video memory nor the color registers.
    #expect(throws: NeXTBusError(address: 0x2C00_0000, write: false)) { try cube.readByte(at: 0x2C00_0000) }
    #expect(throws: MachineError.self) { try cube.readByte(at: 0x0201_8100) }
    #expect(throws: MachineError.self) { try cube.writeByte(0, at: 0x0201_8180) }
}

@Test(arguments: [CPUModel.m68000, .m68020, .m68030]) func colorStationNeeds68040(model: CPUModel) {
    #expect(throws: MachineError.self) { try NeXTBus(rom: colorROM(), model: model, machine: .colorStation) }
}

@Test func colorPixelsBecomeRGBA() throws {
    var bus = try NeXTBus(rom: colorROM(), machine: .colorStation)
    try bus.writeWord(0xF0A0, at: 0x2C00_0000) // first pixel: red 15, green 0, blue 10
    let lastRow = UInt32(831 * NeXTBus.colorVideoStride * 2)
    try bus.writeWord(0x05F0, at: 0x2C00_0000 + lastRow + 1119 * 2) // last shown pixel
    try bus.writeWord(0xFFF0, at: 0x2C00_0000 + 1120 * 2) // beyond the shown width
    let pixels = bus.rgbaFrame()
    #expect(pixels.count == 1120 * 832 * 4)
    #expect(Array(pixels[0..<4]) == [255, 0, 170, 255])
    #expect(Array(pixels[4..<8]) == [0, 0, 0, 255])
    #expect(Array(pixels[(1120 * 4)..<(1120 * 4 + 4)]) == [0, 0, 0, 255])
    #expect(Array(pixels.suffix(4)) == [0, 85, 255, 255])
}

@Test func colorVideoRetraceInterrupt() throws {
    var bus = try NeXTBus(rom: colorROM(), machine: .colorStation)
    func advance(_ bus: inout NeXTBus, microseconds: Int) throws {
        for _ in 0..<NeXTBus.instructions(forMicroseconds: microseconds) { try bus.tick() }
    }
    try bus.writeLong(0x0000_2000, at: 0x0200_7800) // unmask the color video interrupt
    try advance(&bus, microseconds: 20_000)
    #expect(try bus.readLong(at: 0x0200_7000) & 0x2000 == 0) // not armed

    try bus.writeByte(0x06, at: 0x0201_8180) // unblank and arm
    #expect(try bus.readByte(at: 0x0201_8180) == 0x06)
    try advance(&bus, microseconds: 15_000) // 68 Hz: one retrace within 14.7 ms
    #expect(try bus.readLong(at: 0x0200_7000) & 0x2000 != 0)
    #expect(bus.interruptLevel == 3)
    #expect(try bus.readByte(at: 0x0201_8180) == 0x04) // armed for one retrace only

    try bus.writeByte(0x05, at: 0x0201_8180) // clear
    #expect(try bus.readLong(at: 0x0200_7000) & 0x2000 == 0)
    #expect(bus.interruptLevel == 0)
    try advance(&bus, microseconds: 30_000)
    #expect(try bus.readLong(at: 0x0200_7000) & 0x2000 == 0)

    // The register repeats every $200 bytes and through the $02100000 mirror; the two
    // memory timing bytes are plain storage.
    try bus.writeByte(0x04, at: 0x0211_9380)
    #expect(try bus.readByte(at: 0x0201_8180) == 0x04)
    try bus.writeByte(0xA5, at: 0x0201_8190)
    try bus.writeByte(0x5A, at: 0x0201_8198)
    #expect(try bus.readByte(at: 0x0201_8190) == 0xA5 && bus.readByte(at: 0x0201_8198) == 0x5A)
    bus.resetDevices()
    #expect(try bus.readByte(at: 0x0201_8180) == 0)
}

@Test func bt463RegistersAndPalette() throws {
    var bus = try NeXTBus(rom: colorROM(), machine: .colorStation)
    let low: UInt32 = 0x0201_8100, high = low + 1, register = low + 2, palette = low + 3
    func address(_ value: UInt16) throws {
        try bus.writeByte(UInt8(truncatingIfNeeded: value), at: low)
        try bus.writeByte(UInt8(value >> 8), at: high)
    }
    // ID register $200 reads $2A and steps to command register 0.
    try address(0x0200)
    #expect(try bus.readByte(at: register) == 0x2A)
    #expect(try bus.readByte(at: low) == 0x01 && bus.readByte(at: high) == 0x02)
    try bus.writeByte(0x48, at: register) // command register 0, then on to register 1
    #expect(try bus.readByte(at: low) == 0x02)
    try address(0x0201)
    #expect(try bus.readByte(at: register) == 0x48)
    try address(0x0220)
    #expect(try bus.readByte(at: register) == 0x0A) // revision

    // Palette entries are three bytes; the address steps after the third.
    try address(0x0010)
    for value: UInt8 in [0x11, 0x22, 0x33, 0x44] { try bus.writeByte(value, at: palette) }
    #expect(try bus.readByte(at: low) == 0x11)
    try address(0x0010)
    #expect(try (0..<4).map { _ in try bus.readByte(at: palette) } == [0x11, 0x22, 0x33, 0x44])
    try address(0x0210) // beyond the 528 entries: ignored, reads zero
    try bus.writeByte(0xFF, at: palette)
    try address(0x0210)
    #expect(try bus.readByte(at: palette) == 0)

    // Window type table entries are 24 bits, low byte first, stored on the third write.
    try address(0x0305)
    for value: UInt8 in [0xAA, 0xBB] { try bus.writeByte(value, at: register) }
    try address(0x0305)
    #expect(try (0..<3).map { _ in try bus.readByte(at: register) } == [0, 0, 0])
    try address(0x0305)
    for value: UInt8 in [0xAA, 0xBB, 0xCC] { try bus.writeByte(value, at: register) }
    try address(0x0305)
    #expect(try (0..<3).map { _ in try bus.readByte(at: register) } == [0xAA, 0xBB, 0xCC])

    // Cursor colors: the two entries in Brooktree's Table 2 are readable and writable.
    try address(0x0101)
    for value: UInt8 in [1, 2, 3] { try bus.writeByte(value, at: register) }
    try address(0x0101)
    #expect(try (0..<3).map { _ in try bus.readByte(at: register) } == [1, 2, 3])
    // Undefined cursor/control addresses ignore writes and hold the address.
    for invalid: UInt16 in [0x0102, 0x0103, 0x0204] {
        try address(invalid)
        for _ in 0..<3 { try bus.writeByte(0xFF, at: register) }
        #expect(try bus.readByte(at: register) == 0)
        #expect(try bus.readByte(at: low) == UInt8(truncatingIfNeeded: invalid))
    }
    try address(0x0220)
    try bus.writeByte(0xFF, at: register)
    #expect(try bus.readByte(at: low) == 0x21)
    try address(0x0220)
    #expect(try bus.readByte(at: register) == 0x0A)
}
