import Foundation
import Testing
@testable import MacXTMachine

struct BankedDelayLoopTests {
    private func machine(board: MachineType, layout: [Int]?, top: UInt32,
                         counter: UInt32, high: UInt32 = 0x0010_0000,
                         start: UInt32 = 0x0010_0000, limit: UInt32 = 100_000) throws -> NeXTMachine {
        func long(_ value: UInt32) -> [UInt16] { [UInt16(value >> 16), UInt16(truncatingIfNeeded: value)] }
        var rom = Data(repeating: 0, count: 64 * 1024)
        rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
        var setup: [UInt16] = []
        for (opcode, address): (UInt16, UInt32) in [(0x227C, 0x0201_A003), (0x247C, 0x0201_A002),
                                                  (0x267C, 0x0201_A001), (0x287C, 0x0201_A000),
                                                  (0x2A7C, counter), (0x283C, start), (0x2A3C, limit),
                                                  (0x4EF9, top)] {
            setup += [opcode] + long(address)
        }
        for (index, word) in setup.enumerated() {
            rom[0x100 + index * 2] = UInt8(word >> 8)
            rom[0x101 + index * 2] = UInt8(truncatingIfNeeded: word)
        }
        let machine = try NeXTMachine(rom: rom, model: .m68040, machine: board, ramBankMegabytes: layout)
        for (index, word) in DelayLoop.words.enumerated() {
            for lane in 0..<2 {
                if let mapped = machine.bus.ramBanks.index(offset: Int(top - NeXTBus.ramBase) + 2 * index + lane) {
                    machine.bus.ram[mapped] = UInt8(truncatingIfNeeded: word >> (8 - lane * 8))
                }
            }
        }
        for lane in 0..<4 {
            if let mapped = machine.bus.ramBanks.index(offset: Int(counter - NeXTBus.ramBase) + lane) {
                machine.bus.ram[mapped] = UInt8(truncatingIfNeeded: high >> (24 - lane * 8))
            }
        }
        machine.bus.useCPUClock(inROM: false)
        #expect(try machine.executeBatch(8) == 8)
        #expect(machine.cpu.programCounter == top)
        return machine
    }

    @Test(arguments: MachineType.allCases)
    func mirrorsAndBoundariesMatchExecution(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        let mirror = UInt32(small << 20)
        let window = UInt32((board.isTurbo ? 32 : board.isColor ? 8 : 16) << 20)
        let base = NeXTBus.ramBase
        let cases: [(UInt32, UInt32)] = [
            (base + mirror + 0x1000, base + mirror + 0x8000),
            (base + mirror - 4, base + mirror + 0x8000),
            (base + 0x1000, base + mirror - 2),
            (base + window - 4, base + 0x8000),
            (base + 0x1000, base + window - 2),
        ]
        for (top, counter) in cases {
            let accelerated = try machine(board: board, layout: [small, small, 0, 0], top: top, counter: counter)
            let plain = try machine(board: board, layout: [small, small, 0, 0], top: top, counter: counter)
            let consumed = try accelerated.passOverDelayLoop(within: 1000)
            #expect(accelerated.delayInstructionsPassed > 0)
            #expect(consumed <= 1000)
            #expect(try plain.executeBatch(consumed) == consumed)
            #expect(accelerated.cpu.registerSnapshot == plain.cpu.registerSnapshot)
            #expect(accelerated.instructions == plain.instructions)
            #expect(accelerated.bus.deviceMicroseconds == plain.bus.deviceMicroseconds)
            #expect(accelerated.bus.eventCounterLatch == plain.bus.eventCounterLatch)
            #expect(accelerated.bus.memoryWrites == plain.bus.memoryWrites)
            #expect(try accelerated.bus.longRead(at: counter) == 0x0010_0000)
            // Recheck cached recognition against canonical memory, not the unused alias backing.
            let mapped = try #require(accelerated.bus.ramBanks.index(offset: Int(top - base)))
            accelerated.bus.ram[mapped] = 0
            #expect(try accelerated.passOverDelayLoop(within: 1000) == 0)
        }
    }

    @Test(arguments: MachineType.allCases)
    func emptyBanksDoNotAccelerate(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        let window = UInt32((board.isTurbo ? 32 : board.isColor ? 8 : 16) << 20)
        let base = NeXTBus.ramBase
        let emptyCode = try machine(board: board, layout: [small, 0, 0, 0],
                                    top: base + window, counter: base + 0x8000)
        // Stale backing storage must not make an empty bank look populated.
        for (index, word) in DelayLoop.words.enumerated() {
            emptyCode.bus.ram[Int(window) + 2 * index] = UInt8(word >> 8)
            emptyCode.bus.ram[Int(window) + 2 * index + 1] = UInt8(truncatingIfNeeded: word)
        }
        #expect(try emptyCode.passOverDelayLoop(within: 1000) == 0)
        #expect(emptyCode.delayInstructionsPassed == 0)
        for counter in [base + window, base + window - 2] {
            let emptyCounter = try machine(board: board, layout: [small, 0, 0, 0],
                                           top: base + 0x1000, counter: counter, start: 0, limit: 0x7FFF_FFFF)
            let consumed = try emptyCounter.passOverDelayLoop(within: 1000)
            #expect(consumed > 0 && consumed <= DelayLoop.longestPass)
            #expect(emptyCounter.delayInstructionsPassed == 0)
        }
    }

    @Test func defaultLayoutStillAccelerates() throws {
        let accelerated = try machine(board: .cube, layout: nil, top: NeXTBus.ramBase + 0x1000,
                                      counter: NeXTBus.ramBase + 0x8000)
        #expect(try accelerated.passOverDelayLoop(within: 1000) > 0)
        #expect(accelerated.delayInstructionsPassed > 0)
    }
}
