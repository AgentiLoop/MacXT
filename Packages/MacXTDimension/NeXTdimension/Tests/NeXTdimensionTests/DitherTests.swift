import Foundation
import Testing
import NeXTdimension

@Test func ditherTransfersMatchByteModel() {
    var board = DimensionBoard(rom: Data())
    var bytes = [UInt8](repeating: 0, count: 512)
    let base: UInt32 = 0xFF00_0000
    var activity = 0
    for width in [1, 2, 4] {
        for offset in 0..<516 {
            let address = base + UInt32(offset)
            let value = UInt32(offset) &* 0x0103_070B ^ 0xDEAD_BEEF
            switch width {
            case 1: board.writeByte(UInt8(truncatingIfNeeded: value), at: address)
            case 2: board.writeWord(UInt16(truncatingIfNeeded: value), at: address)
            default: board.writeLong(value, at: address)
            }
            activity += 1
            if offset + width <= bytes.count {
                for byte in 0..<width {
                    bytes[offset + byte] = UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - byte)))
                }
            }
            for readWidth in [1, 2, 4] {
                let expected: UInt32 = offset + readWidth <= bytes.count
                    ? bytes[offset..<offset + readWidth].reduce(0) { $0 << 8 | UInt32($1) } : 0
                let actual: UInt32
                switch readWidth {
                case 1: actual = UInt32(board.readByte(at: address))
                case 2: actual = UInt32(board.readWord(at: address))
                default: actual = board.readLong(at: address)
                }
                activity += 1
                #expect(actual == expected, "offset \(offset), write \(width), read \(readWidth)")
            }
            #expect(board.activity == activity)
        }
    }
    for offset in bytes.indices {
        #expect(board.readByte(at: base + UInt32(offset)) == bytes[offset])
    }
    #expect(board.vramWrites == 0)
}

@Test func ditherSnapshotKeepsIndependentBytes() {
    var original = DimensionBoard(rom: Data())
    original.writeLong(0x1234_5678, at: 0xFF00_0001)
    var copy = original
    copy.writeLong(0xAABB_CCDD, at: 0xFF00_0001)
    #expect(original.readLong(at: 0xFF00_0001) == 0x1234_5678)
    #expect(copy.readLong(at: 0xFF00_0001) == 0xAABB_CCDD)
    original.writeWord(0x9988, at: 0xFF00_0002)
    #expect(original.readLong(at: 0xFF00_0001) == 0x1299_8878)
    #expect(copy.readLong(at: 0xFF00_0001) == 0xAABB_CCDD)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ND_BENCHMARK"] == "1"))
func ditherTransferBenchmark() {
    var board = DimensionBoard(rom: Data())
    for sample in 0..<7 {
        var checksum: UInt64 = 0
        let start = ProcessInfo.processInfo.systemUptime
        for round: UInt32 in 0..<2_000 {
            for offset: UInt32 in 0..<509 {
                let address = 0xFF00_0000 + offset
                board.writeLong(offset &* 0x0103_070B ^ round, at: address)
                checksum &+= UInt64(board.readLong(at: address))
                board.writeWord(UInt16(truncatingIfNeeded: round), at: address)
                checksum &+= UInt64(board.readWord(at: address))
                board.writeByte(UInt8(truncatingIfNeeded: offset), at: address)
                checksum &+= UInt64(board.readByte(at: address))
            }
        }
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        print("ND DITHER sample \(sample) seconds \(elapsed) checksum \(checksum)")
        #expect(checksum == 2_181_809_783_900_496)
    }
}
