import EmulatorMedia
import Foundation
import M68K
import Testing
@testable import MacXTMachine

@Suite(.serialized) struct BankedCPUTests {
    private let rom = Data(repeating: 0, count: 0x2_0000)

    @Test(arguments: MachineType.allCases)
    func mirrorsAndEmptyBanks(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        let full = board.isTurbo ? 32 : board.isColor ? 8 : 16
        var bus = try NeXTBus(rom: rom, machine: board, ramBankMegabytes: [small, 0, full, small])
        let window = UInt32(full << 20), mirror = UInt32(small << 20)
        for bank: UInt32 in [0, 2, 3] {
            let base = NeXTBus.ramBase + bank * window
            let alias = base + (bank == 2 ? 0 : mirror)
            try bus.writeByte(0xAB, at: alias + 1)
            try bus.writeWord(0xCDEF, at: alias + 2)
            try bus.writeLong(0x1234_5678, at: alias + 4)
            #expect(try bus.readByte(at: base + 1) == 0xAB)
            #expect(try bus.readWord(at: base + 2) == 0xCDEF)
            #expect(try bus.longRead(at: base + 4) == 0x1234_5678)
            try bus.writeLong(0xA1B2_C3D4, at: base + 4)
            #expect(try bus.longRead(at: alias + 4) == 0xA1B2_C3D4)
            if alias != base { #expect(bus.ramBytes[Int(alias - NeXTBus.ramBase) + 4] == 0) }
        }
        let empty = NeXTBus.ramBase + window + 0x1234
        let stores = bus.memoryWrites
        try bus.writeByte(0xFF, at: empty)
        try bus.writeWord(0xFFFF, at: empty + 1)
        try bus.writeLong(.max, at: empty + 3)
        #expect(bus.memoryWrites == stores)
        #expect(try bus.longRead(at: empty) == empty)
        #expect(try bus.readWord(at: empty) == UInt16(empty >> 16))
        #expect(try bus.readWord(at: empty + 2) == UInt16(truncatingIfNeeded: empty))
        for lane: UInt32 in 0..<4 {
            #expect(try bus.readByte(at: empty + lane) == UInt8(truncatingIfNeeded: empty >> ((3 - lane) * 8)))
        }
        #expect(bus.codeVersion(at: empty) == nil)
        #expect(bus.directMemory() == nil)
        #expect(!bus.needsAttention)
    }

    @Test(arguments: MachineType.allCases)
    func boundaryAccessesSplitIntoMappedBytes(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        let full = board.isTurbo ? 32 : board.isColor ? 8 : 16
        let window = UInt32(full << 20), mirror = UInt32(small << 20)
        var bus = try NeXTBus(rom: rom, machine: board, ramBankMegabytes: [small, 0, small, small])
        let boundaries = [NeXTBus.ramBase + mirror, NeXTBus.ramBase + window,
                          NeXTBus.ramBase + 2 * window, NeXTBus.ramBase + 3 * window]
        for boundary in boundaries {
            for width in [2, 4] {
                for preceding in 1..<width {
                    let address = boundary - UInt32(preceding)
                    let bytes: [UInt8] = width == 2 ? [0x12, 0x34] : [0x12, 0x34, 0x56, 0x78]
                    if width == 2 { try bus.writeWord(0x1234, at: address) }
                    else { try bus.writeLong(0x1234_5678, at: address) }
                    var expected: UInt32 = 0
                    for lane in 0..<width {
                        let location = address + UInt32(lane)
                        let offset = location - NeXTBus.ramBase
                        let bank = offset / window
                        let byte: UInt8
                        if bank == 1 {
                            byte = UInt8(truncatingIfNeeded: (location & ~3) >> ((3 - (location & 3)) * 8))
                        } else {
                            byte = bytes[lane]
                            let canonical = Int(bank * window + offset % mirror)
                            #expect(bus.ramBytes[canonical] == byte)
                        }
                        #expect(try bus.readByte(at: location) == byte)
                        expected = expected << 8 | UInt32(byte)
                    }
                    if width == 2 { #expect(try bus.readWord(at: address) == UInt16(expected)) }
                    else { #expect(try bus.longRead(at: address) == expected) }
                }
            }
        }
    }

    @Test func blendWritesMapMirrorsAndBoundaries() throws {
        var bus = try NeXTBus(rom: rom, ramBankMegabytes: [1, 0, 4, 16])
        // "ceil(A+B)", at $18000000, adds pixel levels; adding white (0) leaves them alone.
        for (address, width) in [(UInt32(0x1810_0020), 1), (0x1810_0022, 2), (0x1810_0024, 4),
                                 (0x180F_FFFF, 2), (0x180F_FFFE, 4), (0x18FF_FFFE, 4)] {
            let target = 0x0400_0000 | address & 0x03FF_FFFF
            for lane in 0..<width { try bus.writeByte(0x55, at: target + UInt32(lane)) }
            let version = bus.codeVersion(at: target)
            if width == 1 { try bus.writeByte(0x55, at: address) }
            else if width == 2 { try bus.writeWord(0x5555, at: address) }
            else { try bus.writeLong(0x5555_5555, at: address) }
            #expect(bus.codeVersion(at: target) != version)
            for lane in 0..<width {
                let location = target + UInt32(lane)
                if location < 0x0500_0000 { #expect(try bus.readByte(at: location) == 0xAA) }
            }
        }
        let stores = bus.memoryWrites
        try bus.writeLong(.max, at: 0x1900_1000)
        #expect(bus.memoryWrites == stores)
        #expect(try bus.longRead(at: 0x0500_1000) == 0x0500_1000)
        #expect(throws: NeXTBusError.self) { try bus.longRead(at: 0x1810_0000) }
    }

    @Test(arguments: MachineType.allCases)
    func fullLayoutsKeepDirectMemoryAndIndependentBanks(board: MachineType) throws {
        var bus = try NeXTBus(rom: rom, machine: board)
        #expect(bus.directMemory() != nil)
        #expect(bus.ramBanks.isFull)
        let window = UInt32(bus.ramBanks.windowBytes)
        for bank: UInt32 in 0..<4 { try bus.writeLong(bank + 1, at: NeXTBus.ramBase + bank * window) }
        for bank: UInt32 in 0..<4 { #expect(try bus.longRead(at: NeXTBus.ramBase + bank * window) == bank + 1) }
    }

    @Test func aliasesSharePageVersions() throws {
        var bus = try NeXTBus(rom: rom, ramBankMegabytes: [1, 0, 0, 0])
        let before = bus.codeVersion(at: 0x0400_1000)
        let other = bus.codeVersion(at: 0x0400_2000)
        try bus.writeLong(0x1234_5678, at: 0x0410_1FFE)
        #expect(bus.codeVersion(at: 0x0400_1000) != before)
        #expect(bus.codeVersion(at: 0x0400_2000) != other)
        #expect(bus.codeVersion(at: 0x0410_1000) == bus.codeVersion(at: 0x0400_1000))
        #expect(bus.codeVersion(at: 0x04F0_2000) == bus.codeVersion(at: 0x0400_2000))
        #expect(bus.ramPages[0x101] == 0)
        #expect(bus.ramEpoch == 0)
    }

    @Test func floppyDMAUsesTheCPUMappingAfterReset() throws {
        var bus = try NeXTBus(rom: rom, floppyDrive: true, ramBankMegabytes: [1, 0, 0, 0])
        bus.resetDevices()
        try bus.insertFloppy(Media(data: Data(repeating: 0x5A, count: 1_474_560)))
        func send(_ bytes: [UInt8]) throws { for byte in bytes { try bus.writeByte(byte, at: 0x0201_4105) } }
        try bus.writeLong(.max, at: 0x0200_7800)
        try bus.writeByte(0x40, at: 0x0201_4108)
        try bus.writeByte(0x14, at: 0x0201_4102)
        try send([0x13, 0, 0x58, 0])
        try send([0x03, 0xD1, 0x02])
        try bus.writeByte(0, at: 0x0201_4107)
        try bus.writeLong(0x0410_2000, at: 0x0200_4010)
        try bus.writeLong(0x0410_2200, at: 0x0200_4014)
        try bus.writeLong(0x0005_0000, at: 0x0200_0010)
        let before = bus.codeVersion(at: 0x0400_2000)
        try send([0x46, 0, 0, 0, 1, 2, 1, 0x1B, 0xFF])
        try bus.advance(instructions: NeXTBus.instructions(forMicroseconds: 300_000))
        #expect(try bus.longRead(at: 0x0400_2000) == 0x5A5A_5A5A)
        #expect(try bus.longRead(at: 0x0410_2000) == 0x5A5A_5A5A)
        #expect(bus.codeVersion(at: 0x0400_2000) != before)
        #expect(bus.codeVersion(at: 0x0410_2000) == bus.codeVersion(at: 0x0400_2000))
        #expect(bus.ramPages[0x102] == 0 && bus.ramBytes[0x10_2000] == 0)
        #expect(bus.ramEpoch == 0)
    }

    #if arch(arm64)
    @Test func cachedCodeSeesStoresThroughAnotherMirror() throws {
        var bus = try NeXTBus(rom: rom, ramBankMegabytes: [1, 0, 0, 0])
        let blocks = try #require(MC68040BlockCache())
        blocks.directMemoryAccess = true
        for (index, word) in [UInt16(0x7001), 0x5280, 0x5280, 0x4E73].enumerated() {
            try bus.writeWord(word, at: 0x0400_1000 + UInt32(index * 2))
        }
        var cpu = MC68040()
        cpu.statusRegister = 0x2700
        func run() throws {
            cpu.programCounter = 0x0410_1000
            var done = 0
            try cpu.run(memory: &bus, instructions: 3, executed: &done, routines: NoHostRoutines(), blocks: blocks)
            #expect(done == 3)
        }
        try run()
        #expect(cpu[data: 0] == 3)
        let compiled = blocks.compiled
        try bus.writeWord(0x7007, at: 0x0420_1000)
        try run()
        #expect(cpu[data: 0] == 9)
        #expect(blocks.compiled > compiled && blocks.runs >= 2)
    }
    @Test(arguments: MachineType.allCases, [false, true])
    func inBlockStoresRespectAliasVisibility(board: MachineType, direct: Bool) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        let mirror = UInt32(small << 20)
        for entry in [NeXTBus.ramBase + 0x1000, NeXTBus.ramBase + mirror + 0x1000] {
            for alias in [false, true] {
                var bus = try NeXTBus(rom: rom, machine: board, ramBankMegabytes: [small, 0, 0, 0])
                let blocks = try #require(MC68040BlockCache())
                blocks.directMemoryAccess = direct
                // MOVE.W D0,(A0); MOVEQ #1,D1; ADDQ.L #1,D1. RTE ends compilation.
                for (index, word) in [UInt16(0x3080), 0x7201, 0x5281, 0x4E73].enumerated() {
                    try bus.writeWord(word, at: entry + UInt32(index * 2))
                }
                var cpu = MC68040()
                cpu.statusRegister = 0x2700
                cpu[data: 0] = 0x7207
                cpu[address: 0] = (alias ? NeXTBus.ramBase + 2 * mirror + 0x1000 : entry) + 2
                let stores = bus.memoryWrites
                let version = bus.codeVersion(at: entry)
                cpu.programCounter = entry
                var executed = 0
                try cpu.run(memory: &bus, instructions: 3, executed: &executed, routines: NoHostRoutines(), blocks: blocks)
                #expect(executed == 3 && cpu.programCounter == entry + 6)
                // The cache contract defers alias changes until the block ends; a store
                // at the running address ends the block before its changed instruction.
                #expect(cpu[data: 1] == (alias ? 2 : 8))
                #expect(cpu.statusRegister == 0x2700 && cpu[data: 0] == 0x7207)
                #expect(cpu[address: 0] == (alias ? NeXTBus.ramBase + 2 * mirror + 0x1000 : entry) + 2)
                #expect(blocks.runs == (alias ? 1 : 2))
                #expect(try bus.readWord(at: entry + 2) == 0x7207)
                #expect(try bus.readWord(at: NeXTBus.ramBase + 0x1002) == 0x7207)
                #expect(bus.codeVersion(at: entry) != version)
                #expect(bus.memoryWrites == stores + 1 && bus.ramEpoch == 0)
                #expect(blocks.compiled > 0 && blocks.instructions == 3 && blocks.interpreted == 0)
                #expect(blocks.directStores == 0 && bus.directMemory() == nil)
                let compiled = blocks.compiled
                cpu.programCounter = entry
                executed = 0
                try cpu.run(memory: &bus, instructions: 3, executed: &executed, routines: NoHostRoutines(), blocks: blocks)
                #expect(executed == 3 && cpu.programCounter == entry + 6 && cpu[data: 1] == 8)
                #expect(blocks.compiled > compiled)
                #expect(blocks.instructions == 6 && blocks.interpreted == 0 && blocks.directStores == 0)
                #expect(bus.memoryWrites == stores + 2 && bus.ramEpoch == 0)
            }
        }
    }
    #endif
}
