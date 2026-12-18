import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

@Test func shortROMUsesZeroFilledUpperAperture() throws {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom[0] = 0x12
    rom[rom.count - 1] = 0x34
    var bus = try NeXTBus(rom: rom)
    #expect(try bus.readByte(at: 0) == 0x12)
    #expect(try bus.readByte(at: 0xFFFF) == 0x34)
    #expect(try bus.readByte(at: 0x10000) == 0)
    #expect(try bus.readByte(at: 0x1FFFF) == 0)
    #expect(try bus.readByte(at: 0x0100_FFFF) == 0x34)
    #expect(try bus.readByte(at: 0x0101_FFFF) == 0)
}
