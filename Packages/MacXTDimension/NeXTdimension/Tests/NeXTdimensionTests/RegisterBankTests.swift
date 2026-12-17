import Foundation
import Testing
import NeXTdimension

private let dataOffsets: [UInt32] = [0x340, 0x344, 0x348, 0x350, 0x354, 0x358, 0x35C]
private let dmaOffsets = (0..<16).map { UInt32(0x1000 + $0 * 16) }
private let initialData: [UInt32] = [0, 0, 0, 12, 12, 13, 13]

private func registerValue(_ round: Int, _ index: Int) -> UInt32 {
    UInt32(round) &* 0x0101_0101 ^ UInt32(index) &* 0x1020_4081
}

@Test func dimensionRegisterBanksDecodeAndKeepCopies() {
    var board = DimensionBoard(rom: Data(), slot: 5)
    for (index, offset) in dataOffsets.enumerated() {
        #expect(board.longRead(at: 0xFF00_0000 + offset) == initialData[index])
        board.writeLong(registerValue(7, index), at: 0xFF00_0000 + offset)
    }
    for (index, offset) in dmaOffsets.enumerated() {
        board.writeLong(registerValue(9, index), at: 0xFF80_0000 + offset)
    }
    for offset: UInt32 in 512..<4096 {
        let expected = dataOffsets.firstIndex(of: offset).map { registerValue(7, $0) } ?? 0
        #expect(board.longRead(at: 0x0F00_0000 + offset) == expected)
    }
    for offset: UInt32 in 0..<0x4000 {
        let expected: UInt32
        if let index = dmaOffsets.firstIndex(of: offset) {
            expected = registerValue(9, index == 11 ? 13 : index)
        } else {
            expected = offset == 0 ? 2 : offset == 0x30 ? 0x15 : 0
        }
        #expect(board.longRead(at: 0x0F80_0000 + offset) == expected)
    }
    var saved = board
    for offset in dataOffsets {
        board.writeByte(0xA5, at: 0xFF00_0000 + offset)
        #expect(board.longRead(at: 0xFF00_0000 + offset) == 0xA5)
        board.writeWord(0xBEEF, at: 0xFF00_0000 + offset)
        #expect(board.readByte(at: 0xFF00_0000 + offset) == 0xEF)
        #expect(board.readWord(at: 0xFF00_0000 + offset) == 0xBEEF)
    }
    for offset in dmaOffsets {
        board.writeByte(0xFF, at: 0xFF80_0000 + offset)
        board.writeWord(0xFFFF, at: 0xFF80_0000 + offset)
        #expect(board.readByte(at: 0xFF80_0000 + offset) == 0)
        #expect(board.readWord(at: 0xFF80_0000 + offset) == 0)
    }
    board.writeLong(0x1234_5678, at: 0xFF80_10D0)
    #expect(board.longRead(at: 0xFF80_10B0) == 0x1234_5678)
    board.writeLong(0x8765_4321, at: 0xFF80_10B0)
    #expect(board.longRead(at: 0xFF80_10D0) == 0x8765_4321)
    for (index, offset) in dataOffsets.enumerated() {
        #expect(saved.longRead(at: 0xFF00_0000 + offset) == registerValue(7, index))
    }
    for (index, offset) in dmaOffsets.enumerated() {
        #expect(saved.longRead(at: 0xFF80_0000 + offset) == registerValue(9, index == 11 ? 13 : index))
    }
    board.writeLong(0xAABB_CCDD, at: 0xF800_0000)
    #expect(saved.longRead(at: 0xF800_0000) == 0xAABB_CCDD) // RAM is deliberately shared.
    board.resetRegisters()
    #expect(board.longRead(at: 0xFF80_0030) == 0x15)
    for offset in dmaOffsets { #expect(board.longRead(at: 0xFF80_0000 + offset) == 0) }
    for offset in dataOffsets { #expect(board.longRead(at: 0xFF00_0000 + offset) == 0xBEEF) }
}

@Test func dimensionRegisterHolesAndIICRemainIndependent() {
    var board = DimensionBoard(rom: Data())
    for offset: UInt32 in 0x340..<0x360 where !dataOffsets.contains(offset) {
        board.writeLong(.max, at: 0xFF00_0000 + offset)
        #expect(board.longRead(at: 0xFF00_0000 + offset) == 0)
    }
    for offset: UInt32 in 0x1000..<0x1100 where offset & 15 != 0 {
        board.writeLong(.max, at: 0xFF80_0000 + offset)
        #expect(board.longRead(at: 0xFF80_0000 + offset) == 0)
    }
    for (index, offset) in dataOffsets.enumerated() {
        #expect(board.longRead(at: 0xFF00_0000 + offset) == initialData[index])
    }
    for offset in dmaOffsets { #expect(board.longRead(at: 0xFF80_0000 + offset) == 0) }
    for trigger: UInt32 in [0x360, 0x364] {
        board.writeLong(1, at: 0xFF00_0000 + trigger)
        var saved = board
        for _ in 0..<10 { #expect(board.longRead(at: 0xFF00_0360) == 0x8000_0000) }
        #expect(board.longRead(at: 0xFF00_0360) == 0)
        #expect(saved.longRead(at: 0xFF00_0360) == 0x8000_0000)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ND_REGISTERS_BENCHMARK"] == "1"))
func dimensionRegisterBanksBenchmark() {
    let rounds = 8192
    let addresses = dataOffsets.map { 0xFF00_0000 + $0 } + dmaOffsets.map { 0xFF80_0000 + $0 }
    let expected = (0..<rounds).reduce(UInt64(0)) { sum, round in
        sum + (0..<addresses.count).reduce(UInt64(0)) { $0 + UInt64(registerValue(round, $1)) }
    }
    for retained in [false, true] {
        var samples: [Double] = []
        for sample in 0..<8 {
            var board = DimensionBoard(rom: Data())
            var snapshots: [DimensionBoard] = []
            snapshots.reserveCapacity(retained ? rounds : 0)
            var checksum: UInt64 = 0
            let start = ProcessInfo.processInfo.systemUptime
            for round in 0..<rounds {
                for (index, address) in addresses.enumerated() {
                    board.writeLong(registerValue(round, index), at: address)
                    checksum &+= UInt64(board.longRead(at: address))
                }
                if retained { snapshots.append(board) }
            }
            let elapsed = (ProcessInfo.processInfo.systemUptime - start) * 1000
            #expect(checksum == expected)
            #expect(board.activity == rounds * 30)
            #expect(board.vramWrites == 0)
            for round in snapshots.indices {
                var saved = snapshots[round]
                for (index, address) in addresses.enumerated() {
                    let written = index == 18 ? 20 : index // DMA 11 aliases DMA 13.
                    #expect(saved.longRead(at: address) == registerValue(round, written))
                }
            }
            if sample > 0 { samples.append(elapsed) }
        }
        print("ND REGISTERS retained=\(retained) checksum=\(expected) median_ms=\(samples.sorted()[3]) samples_ms=\(samples)")
    }
}
