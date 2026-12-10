import Testing
@testable import MacXT

@Test func floppyConfigureCollectsThreeParametersAndCancelsPoll() throws {
    var board = BoardRegisters(model: .m68040)
    try board.writeByte(0x80, at: 0x0200_7803)
    try board.writeByte(4, at: 0x0201_4102)
    for value: UInt8 in [0x13, 0, 0x57] {
        try board.writeByte(value, at: 0x0201_41D5)
        #expect(try board.readByte(at: 0x0201_4104) == 0x80)
    }
    // No cancellation until the final parameter arrives.
    for _ in 0..<999_999 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 0)
    try board.writeByte(0, at: 0x0201_4105)
    board.advanceMicrosecond()
    #expect(board.interruptLevel == 0)
    #expect(try board.readByte(at: 0x0201_4102) == 4)
    #expect(try board.readByte(at: 0x0201_4105) == 0) // no result phase
    #expect(throws: MachineError.self) { try board.writeByte(0x08, at: 0x0201_4105) }
    // A completed command permits a fresh CONFIGURE sequence.
    for value: UInt8 in [0x13, 0, 0, 0] { try board.writeByte(value, at: 0x0201_4105) }
    // Disable-poll is not a permanent inhibition of later reset polls.
    try board.writeByte(0x80, at: 0x0201_4104)
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 3)
}

@Test func floppyConfigurePreservesPendingAndAssertedInterrupts() throws {
    for disable: UInt8 in [0, 0x10] {
        var board = BoardRegisters(model: .m68040)
        try board.writeByte(0x80, at: 0x0200_7803)
        try board.writeByte(4, at: 0x0201_4102)
        // Incomplete command must not cancel polling even when disable is set.
        for value: UInt8 in [0x13, 0, disable] { try board.writeByte(value, at: 0x0201_4105) }
        for _ in 0..<1_000_000 { board.advanceMicrosecond() }
        #expect(board.interruptLevel == 3)
        try board.writeByte(0, at: 0x0201_4105)
        #expect(board.interruptLevel == 3) // completion is not acknowledgement
    }
    var board = BoardRegisters(model: .m68040)
    try board.writeByte(0x80, at: 0x0200_7803)
    try board.writeByte(4, at: 0x0201_4102)
    for value: UInt8 in [0x13, 0, 0x40, 0] { try board.writeByte(value, at: 0x0201_4105) }
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 3)
}

@Test func floppyConfigureResetDiscardsPartialCommand() throws {
    for reset in 0..<4 {
        var board = BoardRegisters(model: .m68040)
        try board.writeByte(4, at: 0x0201_4102)
        for value: UInt8 in [0x13, 0, 0x10] { try board.writeByte(value, at: 0x0201_4105) }
        switch reset {
        case 0: try board.writeByte(0, at: 0x0201_4102)
        case 1: try board.writeByte(0x80, at: 0x0201_4104)
        case 2: try board.writeByte(0x20, at: 0x0201_4108)
        default: board.reset()
        }
        #expect(throws: MachineError.self) { try board.writeByte(0, at: 0x0201_4105) }
        for value: UInt8 in [0x13, 0, 0, 0] { try board.writeByte(value, at: 0x0201_4105) }
    }
}

@Test func floppyConfigureRejectsUnsupportedPretrackWithoutCompleting() throws {
    var board = BoardRegisters(model: .m68040)
    try board.writeByte(0x80, at: 0x0200_7803)
    try board.writeByte(4, at: 0x0201_4102)
    for value: UInt8 in [0x13, 0, 0x10] { try board.writeByte(value, at: 0x0201_4105) }
    #expect(throws: MachineError.self) { try board.writeByte(1, at: 0x0201_4105) }
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 3)
    try board.writeByte(0, at: 0x0201_4105) // retry the rejected parameter
    #expect(try board.readByte(at: 0x0201_4104) == 0x80)
    #expect(board.interruptLevel == 3)
    for model in [CPUModel.m68000, .m68020, .m68030] {
        var absent = BoardRegisters(model: model)
        #expect(throws: NeXTBusError(address: 0x0201_4105, write: true)) {
            try absent.writeByte(0x13, at: 0x0201_4105)
        }
    }
}
