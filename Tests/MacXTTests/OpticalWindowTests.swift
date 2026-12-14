import Foundation
import Testing
@testable import MacXTCore

private func blankROM() -> Data {
    var rom = [UInt8](repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x102, with: [0x4E, 0x70])
    return Data(rom)
}

/// Optical disks are not supported: the old controller's registers ($02012000–16, repeating
/// every $20) still answer, so system software probing them sees no bus error, but every
/// read is 0, writes are dropped and no interrupt is raised.
@Test func opticalRegistersAnswerWithNothingBehindThem() throws {
    var bus = try NeXTBus(rom: blankROM())
    try bus.writeLong(0x2000, at: 0x0200_7800)
    for base: UInt32 in [0x0201_2000, 0x0201_2020, 0x0201_3FE0] {
        for register: UInt32 in 0...0x16 {
            try bus.writeByte(0xFF, at: base + register)
            #expect(try bus.readByte(at: base + register) == 0)
        }
        try bus.writeLong(0xFFFF_FFFF, at: base)
        #expect(try bus.readLong(at: base) == 0)
    }
    #expect(bus.interruptLevel == 0)
}
