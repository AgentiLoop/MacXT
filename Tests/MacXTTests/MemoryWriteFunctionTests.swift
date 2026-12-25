import Foundation
import MetalKit
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func mwfROM() -> Data {
    var rom = [UInt8](repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 1, 0])
    // MOVE.L #$1B55AAFF,$0E000000; MOVE.W #$5500,$18000000;
    // MOVE.B #$55,$0D000001; RESET; STOP #$2700.
    // "ceil(A+B)" into white memory twice, then "(1-A)B" of dark gray on light gray, which
    // leaves light gray.
    let program: [UInt8] = [0x23, 0xFC, 0x1B, 0x55, 0xAA, 0xFF, 0x0E, 0, 0, 0,
                           0x33, 0xFC, 0x55, 0, 0x18, 0, 0, 0,
                           0x13, 0xFC, 0, 0x55, 0x0D, 0, 0, 1,
                           0x4E, 0x70, 0x4E, 0x72, 0x27, 0]
    rom.replaceSubrange(0x100..<(0x100 + program.count), with: program)
    return Data(rom)
}

// What each function leaves in a pixel: row = the level in memory, column = the level written
// (0 white, 3 black). The four tables are what the routines of NEXTSTEP 3.3's WindowServer
// give for every pair (`_WF3ConLine`, `_WF2ConLine`, `_WF1ConLine`, `_WF4ConLine`), in the
// order of the addresses that NeXT's header has: $0C/$10 "A+B-AB", $0D/$14 "(1-A)B",
// $0E/$18 "ceil(A+B)", $0F/$1C "AB" (MacXTMachine's CLEANROOM_SPEC.md, 6.9). They are kept
// as numbers, apart from the bus's arithmetic.
private let levelsLeftByNeXTsRoutines: [[[UInt8]]] = [
    [[0, 1, 2, 3], [1, 2, 2, 3], [2, 2, 3, 3], [3, 3, 3, 3]],
    [[0, 0, 0, 0], [1, 1, 0, 0], [2, 1, 1, 0], [3, 2, 1, 0]],
    [[0, 1, 2, 3], [1, 2, 3, 3], [2, 3, 3, 3], [3, 3, 3, 3]],
    [[0, 0, 0, 0], [0, 0, 0, 1], [0, 0, 1, 2], [0, 1, 2, 3]]
]

private func mwfExpected(_ old: UInt8, _ new: UInt8, _ function: Int) -> UInt8 {
    var result: UInt8 = 0
    for shift in stride(from: 0, to: 8, by: 2) {
        result |= levelsLeftByNeXTsRoutines[function][Int(old >> shift & 3)][Int(new >> shift & 3)] << shift
    }
    return result
}

@Test func writeFunctionsAreWhereNeXTsHeaderHasThem() throws {
    var bus = try NeXTBus(rom: mwfROM())
    // Light gray in memory, dark gray written: the four differ.
    for (video, memory, left): (UInt32, UInt32, UInt8) in [
        (0x0C00_0000, 0x1000_0000, 2),      // A+B-AB: 1/3 + 2/3 - 2/9 = 7/9
        (0x0D00_0000, 0x1400_0000, 0),      // (1-A)B: 1/3 of 1/3
        (0x0E00_0000, 0x1800_0000, 3),      // ceil(A+B)
        (0x0F00_0000, 0x1C00_0000, 0)       // AB: 2/9, cut down
    ] {
        try bus.writeByte(0x55, at: NeXTBus.videoBase)
        try bus.writeByte(0xAA, at: video)
        #expect(try bus.readByte(at: NeXTBus.videoBase) == left * 0x55)
        try bus.writeByte(0x55, at: NeXTBus.ramBase)
        try bus.writeByte(0xAA, at: memory)
        #expect(try bus.readByte(at: NeXTBus.ramBase) == left * 0x55)
    }
}

@Test func writeFunctionsExhaustiveBytes() throws {
    var bus = try NeXTBus(rom: mwfROM())
    for function in 0..<4 {
        let alias = UInt32(0x0C00_0000 + function * 0x0100_0000)
        for old in UInt16(0)...255 {
            for new in UInt16(0)...255 {
                try bus.writeByte(UInt8(old), at: NeXTBus.videoBase)
                try bus.writeByte(UInt8(new), at: alias)
                #expect(try bus.readByte(at: NeXTBus.videoBase) == mwfExpected(UInt8(old), UInt8(new), function))
            }
        }
    }
}

@Test func writeFunctionLanesAndBanksAndNoReading() throws {
    var bus = try NeXTBus(rom: mwfROM())
    for function in 0..<4 {
        for (base, alias, offsets): (UInt32, UInt32, [UInt32]) in [
            (NeXTBus.videoBase, 0x0C00_0000 + UInt32(function) * 0x0100_0000, [0, 288, 0x3FFFC]),
            (NeXTBus.ramBase, 0x1000_0000 + UInt32(function) * 0x0400_0000,
             [0, 0x00FF_FFFC, 0x0100_0000, 0x0200_0000, 0x0300_0000, 0x03FF_FFFC])
        ] {
            for offset in offsets {
                for width in [1, 2, 4] {
                    try bus.writeLong(0x1B55_AAFF, at: base + offset)
                    switch width {
                    case 1: try bus.writeByte(0xE4, at: alias + offset)
                    case 2: try bus.writeWord(0xE4AA, at: alias + offset)
                    default: try bus.writeLong(0xE4AA_5500, at: alias + offset)
                    }
                    let old: [UInt8] = [0x1B, 0x55, 0xAA, 0xFF]
                    let new: [UInt8] = [0xE4, 0xAA, 0x55, 0]
                    for lane in 0..<4 {
                        #expect(try bus.readByte(at: base + offset + UInt32(lane)) ==
                                (lane < width ? mwfExpected(old[lane], new[lane], function) : old[lane]))
                    }
                    // Nothing answers a read through a write function.
                    #expect(throws: NeXTBusError.self) { try bus.readByte(at: alias + offset) }
                    #expect(throws: NeXTBusError.self) { try bus.readWord(at: alias + offset) }
                    #expect(throws: NeXTBusError.self) { try bus.longRead(at: alias + offset) }
                }
            }
        }
    }
}

@Test func writeFunctionBoundariesAndReset() throws {
    var bus = try NeXTBus(rom: mwfROM())
    for address: UInt32 in [0x0BFF_FFFF, 0x0C04_0000, 0x0CFF_FFFF, 0x0D04_0000,
                            0x0DFF_FFFF, 0x0E04_0000, 0x0EFF_FFFF, 0x0F04_0000,
                            0x0FFF_FFFF] {
        #expect(throws: MachineError.self) { try bus.readByte(at: address) }
        #expect(throws: MachineError.self) { try bus.writeByte(0xFF, at: address) }
    }
    // Slot 2's NextBus board space starts at $20000000 and bus-errors (NBICTests).
    #expect(throws: NeXTBusError.self) { try bus.readByte(at: 0x2000_0000) }
    #expect(throws: NeXTBusError.self) { try bus.writeByte(0xFF, at: 0x2000_0000) }
    for function in UInt32(0)..<4 {
        let alias = 0x0C00_0000 + function * 0x0100_0000
        try bus.writeByte(0x55, at: NeXTBus.videoBase + 0x3FFFF)
        try bus.writeByte(0xAA, at: alias + 0x3FFFF)
        #expect(try bus.readByte(at: NeXTBus.videoBase + 0x3FFFF) == mwfExpected(0x55, 0xAA, Int(function)))
        #expect(throws: NeXTBusError.self) { try bus.readWord(at: alias + 0x3FFFF) }
    }
    try bus.writeByte(0x55, at: 0x1800_0000)
    try bus.writeByte(0xAA, at: 0x0E00_0000)
    bus.resetDevices()
    #expect(try bus.readByte(at: NeXTBus.ramBase) == 0x55)
    #expect(try bus.readByte(at: NeXTBus.videoBase) == 0xAA)
    try bus.writeByte(0x55, at: 0x0E00_0000)
    #expect(try bus.readByte(at: NeXTBus.videoBase) == 0xFF)
}

@Test(arguments: CPUModel.allCases) func writeFunctionsGuestExecution(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: mwfROM(), model: model)
    try machine.run(instructions: 10)
    #expect(machine.cpu.isStopped)
    #expect(machine.instructions == 5)
    #expect(try machine.bus.longRead(at: NeXTBus.videoBase) == 0x1B55_AAFF)
    #expect(try machine.bus.readWord(at: NeXTBus.ramBase) == 0x5500)
    try machine.reset()
    #expect(try machine.bus.longRead(at: NeXTBus.videoBase) == 0x1B55_AAFF)
    #expect(try machine.bus.readWord(at: NeXTBus.ramBase) == 0x5500)
}

@Test @MainActor func metalDisplaysWriteFunctionPixels() throws {
    let device = try #require(MTLCreateSystemDefaultDevice())
    let renderer = try MetalDisplay(device: device)
    var bus = try NeXTBus(rom: mwfROM())
    for offset in UInt32(0)..<UInt32(NeXTBus.videoStride * NeXTBus.videoHeight) {
        try bus.writeByte(0x55, at: 0x0E00_0000 + offset)
        try bus.writeByte(0x55, at: 0x0E00_0000 + offset)
    }
    renderer.upload(bus.rgbaFrame())
    let image = try renderer.renderOffscreen(width: 1120, height: 832)
    for pixel in [0, 560 + 416 * 1120, 1120 * 832 - 1] {
        #expect(Array(image[(pixel * 4)..<(pixel * 4 + 4)]) == [85, 85, 85, 255])
    }
}
