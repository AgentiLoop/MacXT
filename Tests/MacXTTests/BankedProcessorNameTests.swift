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

    /// After the first search only pages stored to are searched again: names stored at any
    /// address the guest can use, in any order of passes, are all changed by the next one.
    @Test(arguments: MachineType.allCases)
    func everyNameStoredBetweenTwoSearchesIsChanged(board: MachineType) throws {
        let small = board.isTurbo || board.isColor ? 2 : 1
        var state: UInt64 = 0x4E65_5854
        func random(_ limit: Int) -> Int {
            state ^= state >> 12; state ^= state << 25; state ^= state >> 27
            return Int((state &* 0x2545_F491_4F6C_DD1D) >> 33) % limit
        }
        for layout in [[small, small, small, small], [small, 0, small, 0]] {
            var bus = try NeXTBus(rom: Data(repeating: 0, count: 0x10000), model: .m68060,
                                  machine: board, ramBankMegabytes: layout)
            let populated = layout.indices.filter { layout[$0] > 0 }
            for _ in 0..<12 {
                // One name to a slot of 100 bytes of a bank, so that none overwrites another.
                let slots = Set((0..<random(8)).map { _ in [populated[random(populated.count)], random((small << 20) / 100 - 1)] })
                let offsets = slots.map { $0[0] * bus.ramBanks.windowBytes + $0[1] * 100 + random(70) }
                for offset in offsets { try load(&bus, at: offset) }
                bus.reportMC68060Name()
                for offset in offsets {
                    let name = try (0..<table.count).map { try bus.readByte(at: NeXTBus.ramBase + UInt32(offset + $0)) }
                    #expect(String(decoding: name, as: UTF8.self) == "Motorola 68060\u{0}\u{0}Motorola 68030")
                    #expect(bus.processorNameDigits.contains(offset + 12))
                }
            }
        }
    }
}
