import Testing
@testable import NeXTDMA

@Suite struct RAMBanksTests {
    @Test(arguments: [false, true], [false, true])
    func layoutsAndMirrors(color: Bool, turbo: Bool) throws {
        let full = try RAMBanks(color: color, turbo: turbo)
        #expect(full.isFull)
        #expect(full.installedBytes == full.addressBytes)
        #expect(full.index(offset: full.addressBytes - 4, count: 4) == full.addressBytes - 4)
        #expect(full.index(offset: full.addressBytes - 3, count: 4) == nil)
        let small = turbo ? 2 : color ? 2 : 1
        let banks = try RAMBanks(megabytes: [small, 0, full.windowBytes >> 20, small], color: color, turbo: turbo)
        #expect(!banks.isFull)
        #expect(banks.installedBytes == full.windowBytes + (small << 21))
        for bank in [0, 3] {
            let base = bank * banks.windowBytes
            #expect(banks.index(offset: base + (small << 20) + 7) == base + 7)
            #expect(banks.index(offset: base + (small << 20) - 1, count: 2) == nil)
        }
        #expect(banks.index(offset: banks.windowBytes) == nil)
        #expect(banks.index(offset: -1) == nil)
        #expect(banks.index(offset: 0, count: 0) == nil)
        for invalid in [[1], [0, 0, 0, 0, 0], [-1, 0, 0, 0], [3, 0, 0, 0]] {
            #expect(throws: RAMBanks.InvalidLayout.self) {
                try RAMBanks(megabytes: invalid, color: color, turbo: turbo)
            }
        }
        let empty = try RAMBanks(megabytes: [0, 0, 0, 0], color: color, turbo: turbo)
        #expect(empty.installedBytes == 0)
        #expect(empty.index(offset: 0) == nil)
    }

    @Test func emptyLanes() {
        let address: UInt32 = 0x0512_3454
        let bytes = (0..<4).map { RAMBanks.emptyByte(at: address + UInt32($0)) }
        #expect(bytes == [0x05, 0x12, 0x34, 0x54])
    }
}
