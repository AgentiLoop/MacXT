import Foundation
import Testing
@testable import MacXTMachine

struct BankedProcessorNameTests {
    private let table = Array("Motorola 68040\u{0}\u{0}Motorola 68030".utf8)

    private func load(_ bus: inout NeXTBus, at offset: Int) throws {
        for (index, byte) in table.enumerated() {
            try bus.writeByte(byte, at: NeXTBus.ramBase + UInt32(offset + index))
        }
    }

    private func check(_ bus: inout NeXTBus, at offset: Int) throws {
        let digit = NeXTBus.ramBase + UInt32(offset + 12)
        let version = bus.codeVersion(at: digit)
        bus.reportMC68060Name()
        #expect(try bus.readByte(at: digit) == UInt8(ascii: "6"))
        #expect(bus.codeVersion(at: digit) != version)
        let canonical = try #require(bus.ramBanks.index(offset: offset + 12))
        #expect(bus.processorNameDigits.contains(canonical))
        let epoch = bus.ramEpoch
        bus.reportMC68060Name()
        #expect(bus.ramEpoch == epoch)
        #expect(bus.processorNameDigits.contains(canonical))
        try bus.writeByte(UInt8(ascii: "4"), at: digit)
        bus.reportMC68060Name()
        #expect(try bus.readByte(at: digit) == UInt8(ascii: "6"))
    }

    @Test(arguments: MachineType.allCases)
    func mirrorsAndPageCrossings(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 0x10000), model: .m68060,
                              machine: board, ramBankMegabytes: [small, 0, 0, 0])
        let offset = (small << 20) + 4090
        bus.reportMC68060Name()
        try load(&bus, at: offset)
        try check(&bus, at: offset)
        #expect(bus.ram[offset + 12] == 0)
    }

    @Test(arguments: MachineType.allCases)
    func mirrorAndBankBoundaries(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        for boundary in [small << 20, (board.isTurbo ? 32 : board.isColor ? 8 : 16) << 20] {
            for before in [12, 13] {
                var bus = try NeXTBus(rom: Data(repeating: 0, count: 0x10000), model: .m68060,
                                      machine: board, ramBankMegabytes: [small, small, 0, 0])
                bus.reportMC68060Name()
                try load(&bus, at: boundary - before)
                try check(&bus, at: boundary - before)
            }
        }
    }

    @Test(arguments: MachineType.allCases)
    func unusedBackingAndEmptyBoundariesAreNotPatched(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 0x10000), model: .m68060,
                              machine: board, ramBankMegabytes: [small, 0, small, 0])
        let unused = (small << 20) + 100
        let empty = bus.ramBanks.windowBytes + 100
        let crossing = bus.ramBanks.windowBytes * 3 - 13
        for offset in [unused, empty] {
            bus.ram.replaceSubrange(offset..<offset + table.count, with: table)
        }
        for (index, byte) in table.enumerated() {
            let offset = crossing + index
            bus.ram[bus.ramBanks.index(offset: offset) ?? offset] = byte
        }
        let epoch = bus.ramEpoch
        bus.reportMC68060Name()
        #expect(bus.ramEpoch == epoch)
        #expect(bus.processorNameDigits.isEmpty)
        #expect(bus.ram[unused + 12] == UInt8(ascii: "4"))
        #expect(bus.ram[empty + 12] == UInt8(ascii: "4"))
    }

    @Test(arguments: MachineType.allCases)
    func defaultLayoutsStillPatchBothTables(board: MachineType) throws {
        var bus = try NeXTBus(rom: Data(repeating: 0, count: 0x10000), model: .m68060, machine: board)
        try load(&bus, at: 4090)
        let other = Array("MC680x0\u{0}68030\u{0}68040\u{0}VAX".utf8)
        for (index, byte) in other.enumerated() {
            try bus.writeByte(byte, at: NeXTBus.ramBase + 8000 + UInt32(index))
        }
        try check(&bus, at: 4090)
        #expect(try bus.readByte(at: NeXTBus.ramBase + 8017) == UInt8(ascii: "6"))
    }
}
