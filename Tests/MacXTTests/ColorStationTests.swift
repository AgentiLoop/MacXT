import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func colorROM() -> Data {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x102, with: [0x4E, 0x70])
    return rom
}

@Test func colorStationIdentityAndMemoryMap() throws {
    var bus = try NeXTBus(rom: colorROM(), machine: .colorStation)
    var cube = try NeXTBus(rom: colorROM())
    #expect(try bus.longRead(at: 0x0200_C000) == 0x0000_3002)
    #expect(try cube.longRead(at: 0x0200_C000) == 0x0000_2002)

    // Four 8 MiB banks: 32 MiB of RAM, nothing above it.
    try bus.writeByte(0x5A, at: 0x05FF_FFFF)
    #expect(try bus.readByte(at: 0x05FF_FFFF) == 0x5A)
    #expect(bus.ram.count == 32 * 1024 * 1024)
    #expect(throws: NeXTBusError(address: 0x0600_0000, write: false)) { try bus.readByte(at: 0x0600_0000) }
    #expect(throws: NeXTBusError(address: 0x0600_0000, write: true)) { try bus.writeByte(0, at: 0x0600_0000) }

    // 2 MiB of video memory, once.
    try bus.writeWord(0xF0A0, at: 0x2C00_0000)
    try bus.writeByte(0x77, at: 0x2C1F_FFFF)
    #expect(try bus.readWord(at: 0x2C00_0000) == 0xF0A0)
    #expect(try bus.readByte(at: 0x2C1F_FFFF) == 0x77)
    #expect(throws: NeXTBusError(address: 0x2C20_0000, write: false)) { try bus.readByte(at: 0x2C20_0000) }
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

@Test(arguments: CPUModel.allCases) func colorStationAcceptsAvailableCPU(model: CPUModel) throws {
    _ = try NeXTBus(rom: colorROM(), model: model, machine: .colorStation)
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
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000 == 0) // not enabled

    // NeXT's C16_CMD bits: 1 clears the interrupt, 2 enables it, 4 unblanks. The kernel
    // writes 6, and at each interrupt 5 and then 6 again.
    try bus.writeByte(0x06, at: 0x0201_8180)
    try advance(&bus, microseconds: 15_000) // 68 Hz: one retrace within 14.7 ms
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000 != 0)
    #expect(bus.interruptLevel == 3)

    try bus.writeByte(0x05, at: 0x0201_8180) // clear, and not enabled
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000 == 0)
    #expect(bus.interruptLevel == 0)
    try advance(&bus, microseconds: 30_000)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000 == 0)
    try bus.writeByte(0x06, at: 0x0201_8180)
    try advance(&bus, microseconds: 15_000)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000 != 0)
    try bus.writeByte(0x07, at: 0x0201_8180) // cleared; still enabled for the next one
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000 == 0)
    try advance(&bus, microseconds: 15_000)
    #expect(try bus.longRead(at: 0x0200_7000) & 0x2000 != 0)

    // The register answers at its own address and through the $02100000 mirror; the two
    // memory timing bytes are plain storage.
    try bus.writeByte(0x04, at: 0x0211_8180)
    #expect(try bus.readByte(at: 0x0201_8180) == 0x04)
    #expect(throws: MachineError.self) { try bus.writeByte(0x04, at: 0x0201_8380) }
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
    // ID register $200 is read only, reads 0 (no guest reads it) and steps to command register 0.
    try address(0x0200)
    #expect(try bus.readByte(at: register) == 0)
    #expect(try bus.readByte(at: low) == 0x01 && bus.readByte(at: high) == 0x02)
    try bus.writeByte(0x48, at: register) // command register 0, then on to register 1
    #expect(try bus.readByte(at: low) == 0x02)
    try address(0x0201)
    #expect(try bus.readByte(at: register) == 0x48)
    try address(0x0220)
    #expect(try bus.readByte(at: register) == 0) // revision: read only, reads 0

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

    // Window type table entries are 24 bits, low byte first, each byte kept as it arrives.
    try address(0x0305)
    for value: UInt8 in [0xAA, 0xBB] { try bus.writeByte(value, at: register) }
    try address(0x0305)
    #expect(try (0..<3).map { _ in try bus.readByte(at: register) } == [0xAA, 0xBB, 0])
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
    #expect(try bus.readByte(at: register) == 0)
}
