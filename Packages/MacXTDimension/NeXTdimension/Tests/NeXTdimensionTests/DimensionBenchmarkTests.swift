import Foundation
import Testing
import NeXTdimension

/// Long, word and byte traffic over main memory (every bank, fitted or not) and video memory;
/// returns a checksum of everything read back.
private func memoryTraffic(_ board: inout DimensionBoard, rounds: Int) -> Int {
    var checksum = 0
    for round in 0..<rounds {
        for bank: UInt32 in 0..<4 {
            let base = 0xF800_0000 | bank << 24
            for i: UInt32 in 0..<256 {
                let address = base | (i &* 4_093 &+ UInt32(round) &* 64) & 0x00FF_FFFC
                board.writeLong(i &* 0x0101_0101 ^ UInt32(round), at: address)
                checksum &+= Int(board.longRead(at: address))
                board.writeWord(UInt16(truncatingIfNeeded: i), at: address ^ 2)
                checksum &+= Int(board.readWord(at: address ^ 2))
                checksum &+= Int(board.readByte(at: address | 1))
            }
        }
        for i: UInt32 in 0..<256 {
            let address = 0xFE00_0000 | (i &* 8_191 &+ UInt32(round)) & 0x003F_FFFC
            board.writeLong(i, at: address)
            checksum &+= Int(board.longRead(at: address)) &+ Int(board.readByte(at: address | 3))
        }
    }
    return checksum &+ board.vramWrites &+ board.activity
}

@Test func dimensionMemoryTrafficIsStable() {
    for banks in [[16, 16, 16, 16], [16, 0, 16, 16]] {
        var board = DimensionBoard(rom: Data(), banks: banks)
        let checksum = memoryTraffic(&board, rounds: 4)
        print("ND TRAFFIC \(banks) \(checksum)")
        #expect(checksum == (banks[1] == 0 ? dimensionTrafficChecksums.1 : dimensionTrafficChecksums.0))
    }
}

private let dimensionTrafficChecksums = (8_796_094_336_000, 6_597_070_819_840)

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_ND_BENCHMARK"] == "1"))
func dimensionBenchmark() {
    var board = DimensionBoard(rom: Data(), banks: [16, 16, 16, 16])
    var start = ProcessInfo.processInfo.systemUptime
    let checksum = memoryTraffic(&board, rounds: 2_000)
    let traffic = ProcessInfo.processInfo.systemUptime - start
    let vram = [UInt8](repeating: 0x5A, count: 8 << 20)
    for enabled in [false, true] {
        start = ProcessInfo.processInfo.systemUptime
        var pixels = 0
        for _ in 0..<50 {
            let picture = DimensionBoard.rgba(vram: vram, enabled: enabled, screen: .hd)
            pixels &+= Int(picture[0]) + Int(picture[picture.count - 1])
        }
        let picture = ProcessInfo.processInfo.systemUptime - start
        print("ND BENCH memory \(traffic) s checksum \(checksum), enabled \(enabled) picture \(picture) s checksum \(pixels)")
        #expect(pixels == (enabled ? 17250 : 12750))
    }
}
