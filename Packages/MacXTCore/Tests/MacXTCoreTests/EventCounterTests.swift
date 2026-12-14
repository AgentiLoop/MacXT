import Foundation
import Testing
@testable import MacXTCore

private let counterBase: UInt32 = 0x0201_A000

private func counterBytes(_ board: inout BoardRegisters, base: UInt32 = counterBase) throws -> [UInt8] {
    try (0..<4).map { try board.readByte(at: base + UInt32($0)) }
}

@Test func eventCounterLatchesWrapsAndMirrors() throws {
    for turbo in [false, true] {
        var board = BoardRegisters(model: .m68040, turbo: turbo)
        for elapsed: UInt64 in [0, 1, 0x12345, 0xFFFFF, 0x100000, 0x123456789] {
            board.microseconds = elapsed
            let expected = UInt32(elapsed & 0xFFFFF)
            let bytes = try counterBytes(&board, base: counterBase + 0x1FFC)
            #expect(bytes == [0, UInt8((expected >> 16) & 255), UInt8((expected >> 8) & 255), UInt8(expected & 255)])
            board.microseconds += 37
            for lane in 1..<4 {
                #expect(try board.readByte(at: counterBase + UInt32(lane)) == bytes[lane])
            }
        }
        board.microseconds = 0x12345
        #expect(try counterBytes(&board) == [0, 1, 0x23, 0x45])
        try board.writeByte(0xAB, at: counterBase + 2)
        #expect(try board.readByte(at: counterBase + 2) == 0xAB)
        try board.writeByte(0xFF, at: counterBase)
        #expect(board.eventCounterStart == 0x12345)
        #expect(try board.readByte(at: counterBase + 2) == 0xAB)
        board.microseconds += 0x23456
        #expect(try counterBytes(&board) == [0, 2, 0x34, 0x56])
    }
}

@Test func eventCounterCopiesAndResetPreserveLatchSemantics() throws {
    var board = BoardRegisters(model: .m68040)
    board.microseconds = 0x12345
    _ = try counterBytes(&board)
    let snapshot = board
    board.microseconds = 0x56789
    #expect(try counterBytes(&board) == [0, 5, 0x67, 0x89])
    #expect((0..<4).map { snapshot.eventCounter[$0] } == [0, 1, 0x23, 0x45])
    try board.writeByte(0, at: counterBase)
    try board.writeByte(0xAA, at: counterBase + 3)
    board.reset()
    #expect(board.eventCounterStart == 0x56789)
    #expect(try board.readByte(at: counterBase + 3) == 0xAA)
    board.microseconds += 17
    #expect(try counterBytes(&board) == [0, 0, 0, 17])
}

@inline(never)
private func counterReads(_ board: inout BoardRegisters, rounds: Int, shared: Bool) throws -> UInt64 {
    var total: UInt64 = 0
    for i in 0..<rounds {
        board.microseconds = UInt64(i)
        if shared {
            let snapshot = board
            total += try withExtendedLifetime(snapshot) {
                let first = try board.readByte(at: counterBase)
                return UInt64(first) + UInt64(snapshot.eventCounter[3])
            }
        } else {
            total += UInt64(try board.readByte(at: counterBase))
        }
        for lane: UInt32 in 1..<4 {
            total += UInt64(try board.readByte(at: counterBase + lane))
        }
    }
    return total
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_COUNTER_BENCHMARK"] == "1"))
func eventCounterReadBenchmark() throws {
    let rounds = 200_000
    var expected: UInt64 = 0
    var sharedExtra: UInt64 = 0
    for i in 0..<rounds {
        expected += UInt64((i >> 16 & 15) + (i >> 8 & 255) + (i & 255))
        if i > 0 { sharedExtra += UInt64((i - 1) & 255) }
    }
    for shared in [false, true] {
        var board = BoardRegisters(model: .m68040)
        _ = try counterReads(&board, rounds: 1000, shared: shared)
        var samples: [Double] = []
        for _ in 0..<7 {
            board.microseconds = 0
            _ = try board.readByte(at: counterBase)
            let start = ProcessInfo.processInfo.systemUptime
            let total = try counterReads(&board, rounds: rounds, shared: shared)
            samples.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            #expect(total == expected + (shared ? sharedExtra : 0))
        }
        print("counter shared=\(shared) samples_ms \(samples) median_ms \(samples.sorted()[3]) checksum \(expected + (shared ? sharedExtra : 0))")
    }
}
