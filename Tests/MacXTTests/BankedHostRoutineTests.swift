import Foundation
import M68K
import Testing
@testable import MacXTMachine

struct BankedHostRoutineTests {
    private struct Memory: M68KBus {
        var bus: NeXTBus
        var versions: Bool

        mutating func readByte(at address: UInt32) throws -> UInt8 { try bus.readByte(at: address) }
        mutating func readWord(at address: UInt32) throws -> UInt16 { try bus.readWord(at: address) }
        mutating func longRead(at address: UInt32) throws -> UInt32 { try bus.longRead(at: address) }
        mutating func writeByte(_ value: UInt8, at address: UInt32) throws { try bus.writeByte(value, at: address) }
        mutating func writeWord(_ value: UInt16, at address: UInt32) throws { try bus.writeWord(value, at: address) }
        mutating func writeLong(_ value: UInt32, at address: UInt32) throws { try bus.writeLong(value, at: address) }
        var needsAttention: Bool { bus.needsAttention }
        mutating func runProgress(_ executed: Int) { bus.runProgress(executed) }
        mutating func codeVersion(at address: UInt32) -> UInt64? { versions ? bus.codeVersion(at: address) : nil }
    }

    private func check(board: MachineType, copy: Bool, aliasesCode: Bool,
                       versions: Bool = true, dispatch: Bool = false) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        let mirror = UInt32(small << 20)
        let head = NeXTBus.ramBase + 0x1000
        let source = NeXTBus.ramBase + 0x8000
        let target = head + mirror + (aliasesCode ? (copy ? 4 : 2) : 0x4000)
        var accelerated = Memory(bus: try NeXTBus(rom: Data(repeating: 0, count: 64 * 1024),
                                                machine: board, ramBankMegabytes: [small, 0, 0, 0]),
                                 versions: versions)
        let words = copy ? HostRoutines.copyLoop : HostRoutines.pixelLoop
        for (index, word) in words.enumerated() {
            try accelerated.writeWord(word, at: head + UInt32(index * 2))
        }
        for index in 0..<16 {
            try accelerated.writeLong(0x4E71_4E71, at: source + UInt32(index * 4))
        }
        var plain = accelerated
        var fastCPU = MC68040()
        fastCPU.programCounter = head
        fastCPU.statusRegister = 0x2710
        fastCPU[data: 0] = copy ? 32 : 0x4E71
        fastCPU[address: 0] = source
        fastCPU[address: 1] = copy ? target : 4
        fastCPU[address: 3] = target
        var plainCPU = fastCPU
        let limit = copy ? 20 : 16
        var consumed = 0
        if dispatch {
            try fastCPU.run(memory: &accelerated, instructions: limit, executed: &consumed,
                            routines: HostRoutines())
            try #require(consumed == limit)
        } else {
            try #require(HostRoutines().run(&fastCPU, opcode: words[0], memory: &accelerated,
                                           limit: limit, executed: &consumed))
            try #require(consumed == (aliasesCode ? 1 : limit))
        }
        var executed = 0
        try plainCPU.run(memory: &plain, instructions: consumed, executed: &executed)
        #expect(executed == consumed)
        let sameCPU = fastCPU == plainCPU
        #expect(sameCPU)
        #expect(accelerated.bus.memoryWrites == plain.bus.memoryWrites)
        let sameRAM = accelerated.bus.ram == plain.bus.ram
        #expect(sameRAM)
    }

    @Test(arguments: MachineType.allCases, [false, true])
    func pixelStoreIntoCodeAliasStopsAfterMove(board: MachineType, versions: Bool) throws {
        try check(board: board, copy: false, aliasesCode: true, versions: versions)
    }

    @Test(arguments: MachineType.allCases, [false, true])
    func copyStoreIntoCodeAliasStopsAfterMove(board: MachineType, versions: Bool) throws {
        try check(board: board, copy: true, aliasesCode: true, versions: versions)
    }

    @Test(arguments: MachineType.allCases, [false, true])
    func disjointAliasesStillAccelerate(board: MachineType, versions: Bool) throws {
        try check(board: board, copy: false, aliasesCode: false, versions: versions)
        try check(board: board, copy: true, aliasesCode: false, versions: versions)
    }

    @Test(arguments: MachineType.allCases)
    func cpuDispatchResumesModifiedInstructions(board: MachineType) throws {
        for copy in [false, true] {
            for aliasesCode in [false, true] {
                try check(board: board, copy: copy, aliasesCode: aliasesCode, dispatch: true)
            }
        }
    }
}
