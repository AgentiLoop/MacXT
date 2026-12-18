import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func selectingBoard(timeout: UInt8 = 1, clock: UInt8 = 2) throws -> BoardRegisters {
    var board = BoardRegisters()
    try board.writeByte(0x20, at: 0x0201_4020)
    try board.writeByte(timeout, at: 0x0201_4005)
    try board.writeByte(clock, at: 0x0201_4009)
    try board.writeByte(3, at: 0x0201_4004)
    try board.writeByte(0x12, at: 0x0201_4002)
    try board.writeByte(0x42, at: 0x0201_4003)
    return board
}

// Selection timeout: timeout * 8192 * clockconv / 20 microseconds, a 20 MHz controller.
@Test func espSelectionDeadline() throws {
    for (timeout, clock): (UInt8, UInt8) in [(1, 2), (2, 3), (1, 5)] {
        var board = try selectingBoard(timeout: timeout, clock: clock)
        let duration = Int(timeout) * 8192 * Int(clock) / 20
        #expect(try board.readByte(at: 0x0201_4004) & 0x80 == 0)
        // Changing the registers must not reschedule an in-flight selection.
        try board.writeByte(255, at: 0x0201_4005)
        try board.writeByte(7, at: 0x0201_4009)
        for _ in 0..<(duration - 1) { board.advanceMicrosecond() }
        #expect(try board.readByte(at: 0x0201_4004) & 0x80 == 0)
        board.advanceMicrosecond()
        #expect(try board.readByte(at: 0x0201_4004) == 0x83)
        #expect(try board.readByte(at: 0x0201_4006) == 0)
        #expect(try board.readByte(at: 0x0201_4005) == 0x20)
        #expect(try board.readByte(at: 0x0201_4004) == 3)
        for _ in 0..<duration { board.advanceMicrosecond() }
        #expect(try board.readByte(at: 0x0201_4005) == 0)
    }
}

@Test func espSelectionResetCancelsDeadline() throws {
    for reset in 0..<4 {
        var board = try selectingBoard()
        for _ in 0..<100 { board.advanceMicrosecond() }
        switch reset {
        case 0: board.reset()
        case 1: try board.writeByte(2, at: 0x0201_4003)
        case 2: try board.writeByte(2, at: 0x0201_4020)
        default:
            try board.writeByte(0x40, at: 0x0201_4008)
            try board.writeByte(3, at: 0x0201_4003) // silent bus reset
        }
        for _ in 0..<1000 { board.advanceMicrosecond() }
        #expect(try board.readByte(at: 0x0201_4004) & 0x80 == 0)
    }
}

@Test func espSelectionQueuedFlushAndInterruptGate() throws {
    var board = try selectingBoard()
    try board.writeByte(0, at: 0x0201_4020) // gate board interrupt only
    try board.writeByte(1, at: 0x0201_4003) // queue FIFO flush
    #expect(try board.readByte(at: 0x0201_4007) == 1)
    for _ in 0..<819 { board.advanceMicrosecond() }
    #expect(try board.readByte(at: 0x0201_4004) == 0x83)
    #expect(try board.readByte(at: 0x0200_7002) & 0x10 == 0)
    try board.writeByte(0x20, at: 0x0201_4020)
    #expect(try board.readByte(at: 0x0200_7002) & 0x10 != 0)
    #expect(try board.readByte(at: 0x0201_4007) == 1)
    #expect(try board.readByte(at: 0x0201_4005) == 0x20)
    #expect(try board.readByte(at: 0x0201_4007) == 0)
    #expect(try board.readByte(at: 0x0200_7002) & 0x10 == 0)
}
