import Testing
@testable import MacXTCore
@testable import MacXTMachine

private func selectingBoard(timeout: UInt8 = 1, factor: UInt8 = 4) throws -> BoardRegisters {
    var board = BoardRegisters()
    try board.writeByte(0x20, at: 0x0201_4020)
    try board.writeByte(0x07, at: 0x0201_4008)
    try board.writeByte(timeout, at: 0x0201_4005)
    try board.writeByte(factor, at: 0x0201_4009)
    try board.writeByte(3, at: 0x0201_4004)
    try board.writeByte(0x12, at: 0x0201_4002)
    try board.writeByte(0x42, at: 0x0201_4003)
    return board
}

// A selection nobody answers lasts the time-out register x 8192 / 5 microseconds, whatever the
// clock conversion factor: the factor is set for the chip's clock, 5 MHz a unit. The kernels
// write $99 with factor 4 on the non-turbo boards and factor 5 on the turbo ones: 250 ms.
@Test func espSelectionDeadline() throws {
    for (timeout, factor): (UInt8, UInt8) in [(1, 2), (2, 4), (1, 5)] {
        var board = try selectingBoard(timeout: timeout, factor: factor)
        let duration = Int(timeout) * 8192 / 5
        #expect(try board.readByte(at: 0x0201_4004) & 0x80 == 0)
        // Changing the registers does not move a selection under way.
        try board.writeByte(255, at: 0x0201_4005)
        try board.writeByte(7, at: 0x0201_4009)
        for _ in 0..<(duration - 1) { board.advanceMicrosecond() }
        #expect(try board.readByte(at: 0x0201_4004) & 0x80 == 0)
        board.advanceMicrosecond()
        #expect(try board.readByte(at: 0x0201_4004) == 0x80)
        #expect(try board.readByte(at: 0x0201_4006) == 0)
        #expect(try board.readByte(at: 0x0201_4005) == 0x20)
        #expect(try board.readByte(at: 0x0201_4004) == 0)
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
            try board.writeByte(0x47, at: 0x0201_4008)
            try board.writeByte(3, at: 0x0201_4003) // a bus reset that is not reported
        }
        for _ in 0..<2000 { board.advanceMicrosecond() }
        #expect(try board.readByte(at: 0x0201_4004) & 0x80 == 0)
    }
}

@Test func espSelectionInterruptWaitsForTheBoardsEnableBit() throws {
    var board = try selectingBoard()
    try board.writeByte(0, at: 0x0201_4020) // the board no longer passes the interrupt on
    for _ in 0..<(8192 / 5) { board.advanceMicrosecond() }
    #expect(try board.readByte(at: 0x0201_4004) == 0x80)
    #expect(try board.readByte(at: 0x0200_7002) & 0x10 == 0)
    try board.writeByte(0x20, at: 0x0201_4020)
    #expect(try board.readByte(at: 0x0200_7002) & 0x10 != 0)
    #expect(try board.readByte(at: 0x0201_4007) == 1) // the byte loaded for the selection is still there
    #expect(try board.readByte(at: 0x0201_4005) == 0x20)
    #expect(try board.readByte(at: 0x0200_7002) & 0x10 == 0)
}
