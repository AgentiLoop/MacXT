import Foundation
import Testing
@testable import MacXTMachine

private let counterBase: UInt32 = 0x0201_A000

private func counterBytes(_ board: inout BoardRegisters) throws -> [UInt8] {
    try (0..<4).map { try board.readByte(at: counterBase + UInt32($0)) }
}

/// The count as the ROM's test puts it together (CLEANROOM_SPEC.md 6.4): the first byte read
/// and dropped, the next three as 20 bits.
private func romCount(_ board: inout BoardRegisters) throws -> UInt32 {
    let bytes = try counterBytes(&board)
    return (UInt32(bytes[1]) << 16 | UInt32(bytes[2]) << 8 | UInt32(bytes[3])) & 0xF_FFFF
}

@Test func eventCounterIsTwentyBitsOfMicrosecondsLatchedByItsFirstByte() throws {
    for turbo in [false, true] {
        var board = BoardRegisters(turbo: turbo)
        for elapsed: UInt64 in [0, 1, 0x12345, 0xFFFFF, 0x100000, 0x123456789] {
            board.microseconds = elapsed
            let expected = UInt32(elapsed & 0xFFFFF)
            let bytes = try counterBytes(&board)
            #expect(bytes == [0, UInt8((expected >> 16) & 255), UInt8((expected >> 8) & 255), UInt8(expected & 255)])
            // The three bytes keep the latched count until the first is read again.
            board.microseconds += 37
            for lane in 1..<4 {
                #expect(try board.readByte(at: counterBase + UInt32(lane)) == bytes[lane])
            }
        }
    }
}

@Test func eventCounterPassesTheROMsThreeChecks() throws {
    var board = BoardRegisters()
    board.microseconds = 0xF_FE00
    // d1: it ticks.
    let first = try romCount(&board)
    board.microseconds += 2
    #expect(try romCount(&board) != first)
    // d2: a millisecond is 900 to 1100 counts, also across the wrap at 2^20.
    let before = try romCount(&board)
    board.microseconds += 1000
    let after = try romCount(&board)
    let passed = after >= before ? after - before : after + 0x10_0000 - before
    #expect(before > after && (900...1100).contains(passed))
    // d3: a hundred readings in a row go up evenly.
    var last = try romCount(&board)
    for _ in 0..<100 {
        board.microseconds += 3
        let next = try romCount(&board)
        #expect(next == last + 3)
        last = next
    }
}

@Test func eventCounterIsNotWrittenAndAnswersAtItsFourBytesOnly() throws {
    var board = BoardRegisters()
    board.microseconds = 0x12345
    #expect(try counterBytes(&board) == [0, 1, 0x23, 0x45])
    for lane: UInt32 in 0..<4 { try board.writeByte(0xAB, at: counterBase + lane) }
    board.microseconds = 0x56789
    #expect(try counterBytes(&board) == [0, 5, 0x67, 0x89])
    // A copy keeps its own latch; a reset does not restart the count.
    let snapshot = board
    board.reset()
    board.microseconds += 17
    #expect(try counterBytes(&board) == [0, 5, 0x67, 0x9A])
    #expect(snapshot.eventLatch == 0x56789)
    for address: UInt32 in [counterBase + 4, counterBase + 0x100, counterBase + 0x1FFC] {
        #expect(throws: MachineError.self) { try board.readByte(at: address) }
    }
}
