import Foundation
import Testing
@testable import MacXTCore

/// Execute MOVE.L (A0)+,(A1)+ / BRA, not direct host-side memory writes.
private func transferMachine(board: MachineType, speed: MachineSpeed, destination: UInt32,
                             dimension: Bool = false) throws -> NeXTMachine {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 0, 0x10, 0, 0, 0, 1, 0])
    let address = (0..<4).reversed().map { UInt8(truncatingIfNeeded: destination >> ($0 * 8)) }
    // LEA $04010000,A0; LEA destination,A1; MOVE.L (A0)+,(A1)+; BRA.S back.
    // Pad setup to equal device time at every speed before measuring transfers.
    let padding = Array(repeating: [UInt8](arrayLiteral: 0x4E, 0x71), count: 2 * (speed.rawValue - 1)).flatMap { $0 }
    let program: [UInt8] = [0x41, 0xF9, 4, 1, 0, 0, 0x43, 0xF9] + address + padding + [0x22, 0xD8, 0x60, 0xFC]
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    var eeprom = Data(repeating: 0, count: 128 * 1024)
    // i860 BR to itself, with a NOP delay slot, in CS8 little-endian instruction order.
    eeprom.replaceSubrange(0x1FF00..<0x1FF08, with: [0xFF, 0xFF, 0xFF, 0x6B, 0, 0, 0, 0xA0])
    let machine = try NeXTMachine(rom: rom, model: .m68040, machine: board,
                                  dimensionROM: dimension ? eeprom : nil, speed: speed)
    for index in 0..<65_536 { machine.bus.ram[0x10000 + index] = UInt8(index % 251 + 1) }
    machine.bus.clockSeconds = 1_000_000
    return machine
}

@Test(arguments: MachineType.allCases, MachineSpeed.allCases)
func superChargerCopiesRAMAndVRAMAtSelectedRate(board: MachineType, speed: MachineSpeed) throws {
    let video: UInt32 = board.isTurbo ? 0x0C00_0000 : board.isColor ? 0x2C00_0000 : 0x0B00_0000
    for destination: UInt32 in [0x0404_0000, video] {
        let baseline = try transferMachine(board: board, speed: .normal, destination: destination)
        let machine = try transferMachine(board: board, speed: speed, destination: destination)
        try baseline.run(instructions: 2)
        try machine.run(instructions: 2 * speed.rawValue)
        try baseline.run(instructions: 8192, skippingIdle: true)
        try machine.run(instructions: 8192 * speed.rawValue, skippingIdle: true)
        let bytes = 16_384 * speed.rawValue
        #expect(machine.cpu.registerSnapshot.address[0] == 0x0401_0000 + UInt32(bytes))
        #expect(machine.cpu.registerSnapshot.address[1] == destination + UInt32(bytes))
        for offset in stride(from: 0, to: bytes, by: 4) {
            #expect(try machine.bus.readLong(at: destination + UInt32(offset)) == machine.bus.readLong(at: 0x0401_0000 + UInt32(offset)))
        }
        #expect(try machine.bus.readLong(at: destination + UInt32(bytes)) == 0)
        #expect(machine.idleInstructions == 0)
        #expect(try machine.bus.readLong(at: 0x0201_A000) == baseline.bus.readLong(at: 0x0201_A000))
        #expect(machine.bus.clockSeconds == baseline.bus.clockSeconds)
    }
}

@Test(arguments: MachineSpeed.allCases)
func superChargerCopiesThroughNextBusAtSelectedRate(speed: MachineSpeed) throws {
    for destination: UInt32 in [0x2801_0000, 0x2E00_0000] {
        let baseline = try transferMachine(board: .cube, speed: .normal, destination: destination, dimension: true)
        let machine = try transferMachine(board: .cube, speed: speed, destination: destination, dimension: true)
        try baseline.run(instructions: 2)
        try machine.run(instructions: 2 * speed.rawValue)
        try baseline.run(instructions: 8192, skippingIdle: true)
        try machine.run(instructions: 8192 * speed.rawValue, skippingIdle: true)
        let bytes = 16_384 * speed.rawValue
        #expect(machine.cpu.registerSnapshot.address[1] == destination + UInt32(bytes))
        for offset in stride(from: 0, to: bytes, by: 4) {
            #expect(try machine.bus.readLong(at: destination + UInt32(offset)) == machine.bus.readLong(at: 0x0401_0000 + UInt32(offset)))
        }
        #expect(try machine.bus.readLong(at: destination + UInt32(bytes)) == 0)
        #expect(machine.idleInstructions == 0)
        #expect(try machine.bus.readLong(at: 0x0201_A000) == baseline.bus.readLong(at: 0x0201_A000))
        #expect(try #require(machine.bus.dimension).board.csr0 == #require(baseline.bus.dimension).board.csr0)
        #expect(machine.bus.clockSeconds == baseline.bus.clockSeconds)
    }
}
@Test(arguments: MachineType.allCases, MachineSpeed.allCases)
func boardClockScalesRAMAndVRAMWorkWithoutSpeedingTimers(board: MachineType, speed: MachineSpeed) throws {
    let video: UInt32 = board.isTurbo ? 0x0C00_0000 : board.isColor ? 0x2C00_0000 : 0x0B00_0000
    for destination: UInt32 in [0x0404_0000, video] {
        let machine = try transferMachine(board: board, speed: speed, destination: destination)
        let frequency = (board.isTurbo ? 50 : 25) * speed.rawValue
        #expect(machine.bus.cpuFrequencyMHz == frequency)
        #expect(machine.bus.instructionsPerSecond == frequency * 250_000)
        #expect(machine.bus.instructions(forMicroseconds: 1) == (frequency + 3) / 4)
        try machine.run(instructions: 2 * speed.rawValue)
        let before = try machine.bus.readLong(at: 0x0201_A000)
        let budget = machine.bus.instructions(forMicroseconds: 400)
        #expect(budget == frequency * 100)
        try machine.run(instructions: budget, skippingIdle: true)
        let bytes = budget * 2 // one four-byte MOVE per two instructions
        #expect(machine.cpu.registerSnapshot.address[1] == destination + UInt32(bytes))
        for offset in stride(from: 0, to: bytes, by: 4) {
            #expect(try machine.bus.readLong(at: destination + UInt32(offset)) == machine.bus.readLong(at: 0x0401_0000 + UInt32(offset)))
        }
        #expect(try machine.bus.readLong(at: destination + UInt32(bytes)) == 0)
        #expect(try machine.bus.readLong(at: 0x0201_A000) - before == 400)
    }
}



// MACXT_SC_BENCHMARK=1 swift test -c release --filter superChargerReportsHostThroughput
@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SC_BENCHMARK"] == "1"))
func superChargerReportsHostThroughput() throws {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    // ADDQ.L #1,$04000200; BRA.S back: CPU work that cannot be skipped as idle.
    rom.replaceSubrange(0x100..<0x108, with: [0x52, 0xB9, 4, 0, 2, 0, 0x60, 0xF8])
    for board in MachineType.allCases {
        for speed in MachineSpeed.allCases {
            let machine = try NeXTMachine(rom: rom, model: .m68040, machine: board, speed: speed)
            machine.bus.clockSeconds = 1_000_000
            let budget = (board.isTurbo ? 12_500_000 : 6_250_000) * speed.rawValue
            let started = ProcessInfo.processInfo.systemUptime
            try machine.run(instructions: budget, skippingIdle: true)
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            #expect(machine.instructions == budget && machine.idleInstructions == 0)
            #expect(try machine.bus.readLong(at: 0x0400_0200) == UInt32(budget / 2))
            #expect(machine.bus.clockSeconds == 1_000_001)
            // Report observations, not a host-dependent performance pass/fail threshold.
            print(String(format: "SC BENCH %@ %dx: 1 device second, %d RAM updates, %.6f host seconds, %.3f M instructions/host second",
                         board.rawValue, speed.rawValue, budget / 2, elapsed, Double(budget) / elapsed / 1_000_000))
        }
    }
}
