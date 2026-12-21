import Foundation
import M68K
import Testing
@testable import MacXTMachine

// Local ROM images only; no ROM bytes or extracted fonts are committed.
@Suite(.serialized) struct BankedROMTests {
    @Test(arguments: MachineType.allCases, [false, true])
    func jitLowROMRead(board: MachineType, full: Bool) throws {
        var rom = [UInt8](repeating: 0, count: 0x2_0000)
        // Initial SP $04001000, PC $01000100; MOVE.B $0000023C,D0; NOP.
        rom.replaceSubrange(0..<8, with: [0x04, 0x00, 0x10, 0x00, 0x01, 0x00, 0x01, 0x00])
        rom.replaceSubrange(0x100..<0x108, with: [0x10, 0x39, 0x00, 0x00, 0x02, 0x3C, 0x4E, 0x71])
        rom[0x23C] = 0xA5
        let banks = board.isTurbo ? [8, 0, 2, 32] : board.isColor ? [2, 0, 8, 2] : [4, 0, 1, 16]
        let machine = try NeXTMachine(rom: Data(rom), model: .m68040, machine: board,
                                      ramBankMegabytes: full ? nil : banks)
        machine.runsHostRoutines = false
        machine.blocks = MC68040BlockCache()
        let blocks = try #require(machine.blocks)
        #expect(blocks.directMemoryAccess == full)
        #expect(blocks.chaining)
        for boot in 0..<2 {
            if boot == 1 { try machine.reset() }
            let compiledBefore = blocks.instructions - blocks.interpreted
            #expect(try machine.executeBatch(2) == 2)
            #expect(machine.cpu.m68040[data: 0] == 0xA5)
            #expect(machine.cpu.programCounter == 0x0100_0108)
            #expect(blocks.instructions - blocks.interpreted == compiledBefore + 2)
            #expect(blocks.directStores == 0)
        }
    }

    enum Layout: CaseIterable {
        case mixed, minimum, smallBanks, full
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_BANKED_ROM_TEST"] != nil),
          arguments: MachineType.allCases, Layout.allCases)
    func banksReachMonitor(board: MachineType, layout: Layout) throws {
        let env = ProcessInfo.processInfo.environment
        // Separate opt-in keeps interpreter and compiled boot runs independently selectable.
        let jit = env["MACXT_BANKED_ROM_JIT"] == "1"
        let path = try #require(env[board.isTurbo ? "MACXT_DIAG_TURBO_ROM" : "MACXT_DIAG_ROM"])
        let smallest = board.isTurbo || board.isColor ? 2 : 1
        let banks: [Int]
        switch layout {
        case .mixed: banks = board.isTurbo ? [8, 0, 2, 32] : board.isColor ? [2, 0, 8, 2] : [4, 0, 1, 16]
        case .minimum: banks = [smallest, 0, 0, 0]
        case .smallBanks: banks = Array(repeating: smallest, count: 4)
        case .full: banks = Array(repeating: board.facts.mainMemoryBytes / (4 << 20), count: 4)
        }
        let machine = try NeXTMachine(rom: Data(contentsOf: URL(fileURLWithPath: path)), model: .m68040,
                                      machine: board, ramBankMegabytes: banks)
        if jit {
            machine.blocks = MC68040BlockCache()
            _ = try #require(machine.blocks)
        }
        machine.bootCommand = ""
        let reader = try #require(ROMConsoleTextReader(bootROMImage: machine.bus.rom))
        let memoryCode = Array(machine.clockRAM[10...11])
        for boot in 0..<2 {
            if boot == 1 { try machine.reset() }
            var lines: [String] = []
            for _ in 0..<20 {
                try machine.run(instructions: 20_000_000)
                lines = reader.lines(in: machine)
                if lines.contains(where: { $0.contains("NeXT>") }) { break }
            }
            print("Banked ROM \(board.rawValue) jit=\(jit) boot=\(boot) banks=\(banks): \(lines.joined(separator: " | "))")
            #expect(lines.contains { $0.contains("NeXT>") })
            #expect(lines.contains { $0.contains("System test passed") })
            #expect(!lines.contains { $0.contains("System test failed") })
            #expect(lines.contains("Memory size \(banks.reduce(0, +))MB"))
            #expect(Array(machine.clockRAM[10...11]) == memoryCode)
            #expect(machine.mainMemoryBytes == banks.reduce(0, +) << 20)
            #expect(machine.ramBankMegabytes == banks)
            #expect((machine.bus.directMemory() != nil) == (layout == .full))
            if let blocks = machine.blocks {
                #expect(blocks.instructions > 0)
                #expect(blocks.directMemoryAccess == (layout == .full))
                if layout != .full { #expect(blocks.directStores == 0) }
            }
        }
    }
}
