import MC68HC68T1Clock
import Foundation
import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func nvramByte(_ input: UInt8, rtc: inout RTCSerial) throws -> UInt8 {
    var result: UInt8 = 0
    for bit in (0..<8).reversed() {
        result = result << 1 | (try rtc.exchange(input & (1 << bit) != 0) ? 1 : 0)
    }
    return result
}

private func nvramContents(_ rtc: inout RTCSerial) throws -> [UInt8] {
    rtc.resetInterface()
    _ = try nvramByte(0, rtc: &rtc)
    return try (0..<32).map { _ in try nvramByte(0, rtc: &rtc) }
}

private func nvramSum(_ bytes: [UInt8]) -> UInt32 {
    let total = stride(from: 0, to: 32, by: 2).reduce(UInt32(0)) {
        $0 + UInt32(bytes[$1]) * 256 + UInt32(bytes[$1 + 1])
    }
    let folded = (total & 0xFFFF) + (total >> 16)
    return (folded & 0xFFFF) + (folded >> 16)
}

@Test func nvramDefaultsLayoutAndChecksum() throws {
    for identity in [[UInt8](repeating: 0, count: 6), [0, 0, 15, 18, 52, 86], [UInt8](repeating: 255, count: 6)] {
        var rom = [UInt8](repeating: 0, count: 14)
        rom.replaceSubrange(8..<14, with: identity)
        var rtc = RTCSerial(rom: rom)
        let bytes = try nvramContents(&rtc)
        #expect(Array(bytes[0..<4]) == [0x94, 0x0F, 0x40, 0])
        #expect(Array(bytes[4..<10]) == identity)
        #expect(Array(bytes[10..<18]) == [0xFB, 0x6D, 0, 0, 0x0B, 0, 0, 0x20])
        #expect(Array(bytes[18..<30]) == [0x73, 0x64] + [UInt8](repeating: 0, count: 10))
        #expect(nvramSum(bytes) == 0xFFFF)
        let simms = UInt16(bytes[10]) << 8 | UInt16(bytes[11])
        for bank in 0..<4 { #expect((simms >> (bank * 3)) & 7 == 5) }
    }
}

@Test func nvramResetPreservesGuestWritesAndChecksum() throws {
    var rtc = RTCSerial(rom: [UInt8](repeating: 0, count: 14))
    let initial = try nvramContents(&rtc)
    rtc.resetInterface()
    _ = try nvramByte(0x92, rtc: &rtc)
    _ = try nvramByte(0x65, rtc: &rtc)
    _ = try nvramByte(0x6E, rtc: &rtc)
    rtc.reset()
    let changed = try nvramContents(&rtc)
    #expect(Array(changed[18..<20]) == [0x65, 0x6E])
    #expect(Array(changed[30..<32]) == Array(initial[30..<32])) // guest owns checksum updates
    #expect(nvramSum(changed) != 0xFFFF)
    var cold = RTCSerial(rom: [UInt8](repeating: 0, count: 14))
    #expect(try nvramContents(&cold) == initial)
}

private func nvramBusByte(_ input: UInt8, bus: inout NeXTBus) throws -> UInt8 {
    var result: UInt8 = 0
    for bit in (0..<8).reversed() {
        let pins: UInt8 = 1 | (input & (1 << bit) != 0 ? 4 : 0)
        try bus.writeByte(pins | 2, at: 0x0200_D002)
        try bus.writeByte(pins, at: 0x0200_D002)
        result = result << 1 | ((try bus.readByte(at: 0x0200_D002) >> 2) & 1)
    }
    return result
}

@Test(arguments: CPUModel.allCases)
func nvramColdStartAndResetThroughSCR2(model: CPUModel) throws {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<14, with: [0x04, 0x00, 0x10, 0x00, 0, 0, 0, 0x20, 0, 0, 15, 18, 52, 86])
    let machine = try NeXTMachine(rom: rom, model: model)
    try machine.bus.writeByte(1, at: 0x0200_D002)
    _ = try nvramBusByte(0, bus: &machine.bus)
    let bytes = try (0..<32).map { _ in try nvramBusByte(0, bus: &machine.bus) }
    #expect(Array(bytes[4..<10]) == Array(rom[8..<14]))
    #expect(Array(bytes[18..<20]) == [0x73, 0x64])
    #expect(nvramSum(bytes) == 0xFFFF)
    try machine.bus.writeByte(0, at: 0x0200_D002)
    _ = try nvramBusByte(0x92, bus: &machine.bus)
    _ = try nvramBusByte(0x65, bus: &machine.bus)
    _ = try nvramBusByte(0x6E, bus: &machine.bus)
    try machine.reset()
    _ = try nvramBusByte(0x12, bus: &machine.bus)
    #expect(try nvramBusByte(0, bus: &machine.bus) == 0x65)
    #expect(try nvramBusByte(0, bus: &machine.bus) == 0x6E)
}
