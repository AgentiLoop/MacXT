import Foundation
import Testing
@testable import MacXTMachine

private func diagnosticMachine(_ code: [UInt8] = [0x60, 0xFE]) throws -> NeXTMachine {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x100 + code.count, with: code)
    return try NeXTMachine(rom: rom, model: .m68040)
}

private func pollInput(_ machine: NeXTMachine) throws {
    try machine.bus.writeByte(0x02, at: 0x0200_E002)
    try machine.bus.writeByte(0xC6, at: 0x0200_E003)
    try machine.bus.writeLong(0x01FF_FFF1, at: 0x0200_E004)
}

@Test func diagnosticInputCountsAcknowledgedWordsOnly() throws {
    let machine = try diagnosticMachine()
    try pollInput(machine)
    try machine.bus.key(0x4A, down: true)
    #expect(machine.inputStatistics.keyboard == 0)
    _ = try machine.bus.readByte(at: 0x0200_E001)
    #expect(machine.inputStatistics.keyboard == 0)
    _ = try machine.bus.readByte(at: 0x0200_E00B)
    for _ in 0..<3 { _ = try machine.bus.longRead(at: 0x0200_E008) }
    #expect(machine.inputStatistics.keyboard == 1)
    machine.bus.mouse(dx: 1, dy: -2, left: false, right: false)
    _ = try machine.bus.readWord(at: 0x0200_E008)
    _ = try machine.bus.readWord(at: 0x0200_E00A)
    #expect(machine.inputStatistics.mouse == 1)
    // Replies to monitor queries are not keyboard or mouse events.
    try machine.bus.writeByte(0xC5, at: 0x0200_E003)
    for reply: UInt32 in [0xEF00_0000, 0xF000_0000] {
        try machine.bus.writeLong(reply, at: 0x0200_E004)
        _ = try machine.bus.longRead(at: 0x0200_E008)
    }
    #expect(machine.inputStatistics.keyboard == 1)
    #expect(machine.inputStatistics.mouse == 1)
    // An overwritten, unread key does not count as consumed.
    try machine.bus.key(0x4A, down: false)
    machine.bus.mouse(dx: 0, dy: 0, left: true, right: false)
    _ = try machine.bus.longRead(at: 0x0200_E008)
    #expect(machine.inputStatistics.keyboard == 1)
    #expect(machine.inputStatistics.mouse == 2)
    try machine.reset()
    #expect(machine.inputStatistics.keyboard == 1)
    #expect(machine.inputStatistics.mouse == 2)
    try pollInput(machine)
    try machine.bus.key(0x4A, down: false)
    _ = try machine.bus.longRead(at: 0x0200_E008)
    #expect(machine.inputStatistics.keyboard == 2)
}

@Test func diagnosticRegisterWidthsMirrorsAndFailures() throws {
    let machine = try diagnosticMachine()
    var records: [RegisterAccess] = []
    machine.registerAccessObserver = { records.append($0) }
    _ = try machine.bus.longRead(at: 0x0200_7800)
    #expect(records.isEmpty)
    machine.bus.registerAccessContext = (0x100, 17)
    try machine.bus.writeLong(0x1234_5678, at: 0x0200_7800)
    _ = try machine.bus.readByte(at: 0x0200_7800)
    _ = try machine.bus.readWord(at: 0x0200_7800)
    _ = try machine.bus.longRead(at: 0x0200_7800)
    _ = try machine.bus.longRead(at: 0x0210_7800)
    try machine.bus.writeWord(0x1234, at: 0x0200_7800)
    try machine.bus.writeByte(0x12, at: 0x0200_7800)
    #expect(records.map(\.byteCount) == [4, 1, 2, 4, 4, 2, 1])
    #expect(records.map(\.isWrite) == [true, false, false, false, false, true, true])
    #expect(records[0].value == 0x1234_5678)
    #expect(records[3].value == records[4].value)
    #expect(records[4].address == 0x0210_7800)
    #expect(records.allSatisfy { $0.instructionAddress == 0x100 && $0.instruction == 17 && !$0.failed })
    #expect(throws: (any Error).self) { try machine.bus.writeWord(0xABCD, at: 0x0200_E004) }
    #expect(records.count == 8)
    #expect(records.last?.failed == true)
    #expect(records.last?.byteCount == 2)
    #expect(records.last?.value == 0xABCD)
    #expect(machine.bus.registerAccessContext?.instruction == 17)
    _ = try machine.bus.readByte(at: 0x0200_7800)
    #expect(records.count == 9)
    // Ordinary memory and accesses outside a CPU step are not recorded.
    _ = try machine.bus.longRead(at: 0x100)
    try machine.bus.writeLong(0, at: 0x0400_0000)
    machine.bus.registerAccessContext = nil
    _ = try machine.bus.longRead(at: 0x0200_7800)
    #expect(records.count == 9)
}

@Test func diagnosticCPUReadIsAttributedAndStopsExactly() throws {
    // MOVE.L $0200E008,D0; BRA back to the MOVE.
    let machine = try diagnosticMachine([0x20, 0x39, 0x02, 0x00, 0xE0, 0x08, 0x60, 0xF8])
    try pollInput(machine)
    machine.key(0x4A, down: true)
    var records: [RegisterAccess] = []
    var visits: [Int] = []
    machine.registerAccessObserver = { records.append($0) }
    machine.beforeInstruction = { _, instruction in
        visits.append(instruction)
        return instruction < 5
    }
    machine.efficient = true
    try machine.run(instructions: 1000, skippingIdle: true)
    #expect(machine.instructions == 5)
    #expect(machine.programCounter == 0x106)
    #expect(visits == [0, 1, 2, 3, 4, 5])
    #expect(records.count == 3)
    #expect(records.map(\.instruction) == [0, 2, 4])
    #expect(records.allSatisfy { $0.instructionAddress == 0x100 && $0.address == 0x0200_E008 && $0.byteCount == 4 })
    #expect(machine.inputStatistics.keyboard == 1)
    #expect(machine.bus.registerAccessContext == nil)
    #expect(machine.idleInstructions == 0)
    machine.beforeInstruction = nil
    machine.registerAccessObserver = nil
    try machine.run(instructions: 10)
    #expect(machine.instructions == 15)
    #expect(records.count == 3)
}

@Test func diagnosticStopBeforeFirstInstructionAndObserverOnly() throws {
    let machine = try diagnosticMachine([0x20, 0x39, 0x02, 0x00, 0x78, 0x00, 0x60, 0xF8])
    machine.beforeInstruction = { _, _ in false }
    try machine.run(instructions: 100)
    #expect(machine.instructions == 0)
    #expect(machine.programCounter == 0x100)
    machine.beforeInstruction = nil
    var records: [RegisterAccess] = []
    machine.registerAccessObserver = { records.append($0) }
    try machine.run(instructions: 8, skippingIdle: true)
    #expect(records.map(\.instruction) == [0, 2, 4, 6])
    #expect(machine.instructions == 8)
    #expect(machine.bus.registerAccessContext == nil)
}
