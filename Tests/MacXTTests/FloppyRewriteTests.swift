import EmulatorMedia
import Intel82077
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private struct FloppyRig {
    var bus: NeXTBus
    init(_ board: MachineType, media: Media) throws {
        bus = try NeXTBus(rom: Data(count: 128 * 1024), machine: board, floppyDrive: true)
        try bus.insertFloppy(media)
        try bus.writeByte(0x40, at: 0x0201_4108)
        try bus.writeByte(0x14, at: 0x0201_4102)
        try command([0x13, 0, 0x58, 0])
    }
    mutating func command(_ bytes: [UInt8]) throws {
        for byte in bytes { try bus.writeByte(byte, at: 0x0201_4105) }
    }
    mutating func advance(_ microseconds: Int = 100_000) throws {
        try bus.advance(instructions: bus.instructions(forMicroseconds: microseconds))
    }
    mutating func result() throws -> [UInt8] {
        try (0..<7).map { _ in try bus.readByte(at: 0x0201_4105) }
    }
    mutating func dma(_ bytes: [UInt8], toMemory: Bool = false) throws {
        for (index, byte) in bytes.enumerated() { try bus.writeByte(byte, at: 0x0400_1000 + UInt32(index)) }
        try bus.writeLong(0x0400_1000, at: 0x0200_4010)
        try bus.writeLong(0x0400_1000 + UInt32((bytes.count + 15) & ~15), at: 0x0200_4014)
        try bus.writeLong((bus.turbo ? 0x0090_0000 : 0x0030_0000) | (toMemory ? 0x0005_0000 : 0x0001_0000), at: 0x0200_0010)
    }
}

@Test(arguments: MachineType.allCases)
func floppyRewriteFormatsInterleavedIDsWithFill(board: MachineType) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-format-\(UUID()).img")
    try Data(repeating: 0x39, count: 1_474_560).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var rig = try FloppyRig(board, media: Media(url: url, writable: true))
    try rig.dma([0, 0, 3, 2, 0, 0, 1, 2])
    try rig.command([0x4D, 0, 2, 2, 0x54, 0xE5])
    try rig.advance()
    #expect(try rig.bus.longRead(at: 0x0200_7000) & Floppy.interrupt != 0)
    let result = try rig.result()
    #expect(result[0] & 0x40 == 0)
    let stored = try Data(contentsOf: url)
    #expect(stored[0..<512].allSatisfy { $0 == 0xE5 })
    #expect(stored[512..<1024].allSatisfy { $0 == 0x39 })
    #expect(stored[1024..<1536].allSatisfy { $0 == 0xE5 })
}

@Test(arguments: MachineType.allCases)
func floppyRewriteValidationAlwaysCompletes(board: MachineType) throws {
    var rig = try FloppyRig(board, media: Media(data: Data(count: 1_474_560)))
    for command: [UInt8] in [[0x4D, 0, 2, 2, 0x54, 0], [0x46, 0, 0, 0, 2, 2, 1, 0x1B, 0xFF]] {
        try rig.command(command)
        try rig.advance()
        #expect(try rig.bus.longRead(at: 0x0200_7000) & Floppy.interrupt != 0)
        #expect(try rig.result()[0] & 0x40 != 0)
    }
}

@Test(arguments: MachineType.allCases)
func floppyRewriteResetDiscardsUnreadResults(board: MachineType) throws {
    var rig = try FloppyRig(board, media: Media(data: Data(count: 1_474_560)))
    try rig.command([0x1F])
    try rig.advance(2_000)
    try rig.bus.writeByte(0x80, at: 0x0201_4104)
    #expect(try rig.bus.readByte(at: 0x0201_4105) == 0)
    #expect(try rig.bus.readByte(at: 0x0201_4104) & 0x40 == 0)
    try rig.command([0x13, 0, 0x58, 0])
    try rig.dma([UInt8](repeating: 0, count: 512), toMemory: true)
    try rig.command([0x46, 0, 0, 0, 1, 2, 1, 0x1B, 0xFF])
    try rig.advance()
    #expect(try rig.result() == [0x40, 0x80, 0, 0, 0, 2, 2])
}

@Test(arguments: MachineType.allCases)
func floppyRewriteRoundTripsSector(board: MachineType) throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("MacXT-rw-\(UUID()).img")
    try Data(count: 1_474_560).write(to: url)
    defer { try? FileManager.default.removeItem(at: url) }
    var rig = try FloppyRig(board, media: Media(url: url, writable: true))
    let bytes = (0..<512).map { UInt8(truncatingIfNeeded: $0 * 11) }
    try rig.dma(bytes)
    try rig.command([0x45, 0, 0, 0, 1, 2, 1, 0x1B, 0xFF])
    try rig.advance()
    #expect(try rig.result() == [0x40, 0x80, 0, 0, 0, 2, 2])
    try rig.dma([UInt8](repeating: 0, count: 512), toMemory: true)
    try rig.command([0x46, 0, 0, 0, 1, 2, 1, 0x1B, 0xFF])
    try rig.advance()
    #expect(try rig.result() == [0x40, 0x80, 0, 0, 0, 2, 2])
    #expect(rig.bus.ram[0x1000..<0x1200].elementsEqual(bytes))
}
