import Foundation
import Testing
import SCSITargetKit
@testable import Intel82077
@testable import MacXTMachine

private func scheduledBoard(turbo: Bool, transfer: Bool) throws -> BoardRegisters {
    let image = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) })
    var board = BoardRegisters(turbo: turbo,
        scsiTargets: [0: try SCSITarget(image: image, medium: .disk)])
    try board.writeByte(0x04, at: 0x0201_4102) // the floppy controller leaves reset: its polling interrupt is due
    guard transfer else { return board }
    let base: UInt32 = 0x0201_4000
    try board.writeByte(7, at: base + 8)
    try board.writeByte(0, at: base + 4)
    try board.writeByte(0x80, at: base + 2)
    for byte: UInt8 in [0x28, 0, 0, 0, 0, 0, 0, 0, 16, 0] {
        try board.writeByte(byte, at: base + 2)
    }
    try board.writeByte(0x42, at: base + 3)
    #expect(try board.readByte(at: base + 5) == 0x18)
    _ = try board.writeDMALong(0x0400_0000, at: 0x0200_4210)
    _ = try board.writeDMALong(0x0400_2000, at: 0x0200_4014)
    _ = try board.writeDMALong(0x0005_0000, at: 0x0200_0010)
    try board.writeByte(0x38, at: base + 0x20)
    try board.writeByte(0, at: base)
    try board.writeByte(0x20, at: base + 1)
    try board.writeByte(0x90, at: base + 3)
    let quiet = board.scsiQuiet
    #expect(!quiet)
    return board
}

@Test func scheduledSCSIAdvanceMatchesIndividualTicks() throws {
    for turbo in [false, true] {
        for transfer in [false, true] {
            var batched = try scheduledBoard(turbo: turbo, transfer: transfer)
            var reference = try scheduledBoard(turbo: turbo, transfer: transfer)
            var fast = BusTiming(baseCPUFrequencyMHz: NeXTBus.cpuFrequencyMHz(turbo: turbo))
            var slow = BusTiming(baseCPUFrequencyMHz: NeXTBus.cpuFrequencyMHz(turbo: turbo))
            var actual = [UInt8](repeating: 0xA5, count: 16384)
            var expected = actual
            for count in [1, 3, 29, 100, 500, 10_000] {
                if !batched.scsiQuiet { #expect(fast.instructionsUntilNextDeviceDeadline(batched.outlook) == 0) }
                try fast.advance(instructions: count, board: &batched, ram: &actual)
                for _ in 0..<count { try slow.advanceDevicesByOneInstruction(board: &reference, ram: &expected) }
                #expect(actual == expected)
                #expect(batched.microseconds == reference.microseconds)
                #expect(batched.clockSeconds == reference.clockSeconds)
                #expect(batched.pendingInterruptBits == reference.pendingInterruptBits)
                #expect(batched.scsiServices == reference.scsiServices)
                let (batchedQuiet, referenceQuiet) = (batched.scsiQuiet, reference.scsiQuiet)
                #expect(batchedQuiet == referenceQuiet)
                #expect(batched.floppy.deadline == reference.floppy.deadline)
                #expect(fast.instructionsUntilNextDeviceDeadline(batched.outlook) == slow.instructionsUntilNextDeviceDeadline(reference.outlook))
                for address: UInt32 in [0x0200_0010, 0x0200_4010, 0x0200_4014] {
                    #expect(batched.readDMALong(at: address) == reference.readDMALong(at: address))
                }
            }
            if transfer {
                #expect(Array(actual.prefix(8192)) == (0..<8192).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) })
            }
            for register: UInt32 in [0, 1, 4, 5, 7] {
                #expect(try batched.readByte(at: 0x0201_4000 + register) == reference.readByte(at: 0x0201_4000 + register))
            }
        }
    }
}

@inline(never)
private func schedulingQueries(_ board: inout BoardRegisters, timing: BusTiming, rounds: Int) -> Int {
    var total = 0
    for i in 0..<rounds {
        board.microseconds = UInt64(i % 997)
        total += timing.instructionsUntilNextDeviceDeadline(board.outlook)
    }
    return total
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SCHEDULING_BENCHMARK"] == "1"))
func scsiSchedulingBenchmark() throws {
    for transfer in [false, true] {
        var board = try scheduledBoard(turbo: false, transfer: transfer)
        var timing = BusTiming(baseCPUFrequencyMHz: 25)
        var ram = [UInt8](repeating: 0, count: 16384)
        try timing.advanceDevicesByOneInstruction(board: &board, ram: &ram)
        let expected = schedulingQueries(&board, timing: timing, rounds: 1_000_000)
        if transfer { #expect(expected == 0) }
        var samples: [Double] = []
        for _ in 0..<7 {
            let start = ProcessInfo.processInfo.systemUptime
            let total = schedulingQueries(&board, timing: timing, rounds: 1_000_000)
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            #expect(total == expected)
        }
        print("scheduling busy=\(transfer) samples_ms \(samples) median_ms \(samples.sorted()[3]) checksum \(expected)")
    }
}
