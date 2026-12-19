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

@Test(arguments: MachineType.allCases)
func nvramStartsAsTheROMLeavesABlankChipWithMacXTsBootChoices(board: MachineType) throws {
    var rtc = RTCSerial(memoryCode: board.facts.memoryCode)
    let bytes = try nvramContents(&rtc)
    #expect(Array(bytes[0..<4]) == [0x94, 0x0F, 0x40, 0])
    #expect(Array(bytes[4..<10]) == [UInt8](repeating: 0, count: 6))
    let memory: [UInt8] = board.isTurbo ? [0x02, 0x49] : (board.isColor ? [0xF2, 0x49] : [0xFB, 0x6D])
    #expect(Array(bytes[10..<18]) == memory + [0, 0, 0x09, 0, 0, 0])
    #expect(Array(bytes[18..<30]) == [0x73, 0x64] + [UInt8](repeating: 0, count: 10))
    #expect(nvramSum(bytes) == 0xFFFF)
}

@Test func nvramResetPreservesGuestWritesAndChecksum() throws {
    var rtc = RTCSerial(memoryCode: 0xFB6D)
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
    var cold = RTCSerial(memoryCode: 0xFB6D)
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
    // The six bytes after the first four are not the ROM's Ethernet address.
    #expect(Array(bytes[4..<10]) == [UInt8](repeating: 0, count: 6))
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

// Opt-in, with the ROMs themselves: MACXT_DIAG_ROM is Rev 2.5 v66, MACXT_DIAG_TURBO_ROM
// Rev 3.3 v74. Each board is started on a blank chip; after its memory test the ROM writes
// the chip, and what it writes is MacXT's start image but for the boot command and the tests.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_DIAG_ROM"] != nil
               || ProcessInfo.processInfo.environment["MACXT_DIAG_TURBO_ROM"] != nil),
      arguments: MachineType.allCases)
func romWritesABlankChipAsMacXTStartsOne(board: MachineType) throws {
    let variable = board.isTurbo ? "MACXT_DIAG_TURBO_ROM" : "MACXT_DIAG_ROM"
    guard let path = ProcessInfo.processInfo.environment[variable] else { return }
    let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: path)), model: .m68040, machine: board)
    machine.clockRAM = [UInt8](repeating: 0, count: 32)
    var ran = 0
    while machine.clockRAM[0] != 0x94 && ran < 700_000_000 {
        try machine.run(instructions: 1_000_000)
        ran += 1_000_000
    }
    try machine.run(instructions: 1_000_000)
    let written = machine.clockRAM
    let ours = RTCSerial(memoryCode: board.facts.memoryCode).clockRAM
    for index in 0..<30 where ![14, 18, 19].contains(index) { #expect(written[index] == ours[index], "byte \(index)") }
    #expect(written[14] == 0x11)
    #expect(Array(written[18..<30]) == Array("en".utf8) + [UInt8](repeating: 0, count: 10))
    #expect(nvramSum(written) == 0xFFFF)
}
