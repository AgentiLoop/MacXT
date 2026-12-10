import Testing
@testable import MacXT

@Test func floppyPerpendicularConsumesExactlyOneParameter() throws {
    for parameter: UInt8 in [0, 3, 0x12, 0x13, 0x80, 0xFF] {
        var board = BoardRegisters(model: .m68040)
        for value: UInt8 in [0x12, parameter] {
            try board.writeByte(value, at: 0x0201_41D5)
            #expect(try board.readByte(at: 0x0201_4104) == 0x80)
            #expect(try board.readByte(at: 0x0201_4100) == 2)
        }
        #expect(throws: MachineError.self) { try board.writeByte(0, at: 0x0201_4105) }
        for value: UInt8 in [3, 0x12, 0x12, 0x13, 0x12, 0x10, 0, 0x12, 0x13] {
            try board.writeByte(value, at: 0x0201_4105)
        }
        #expect(try board.readByte(at: 0x0201_4105) == 0)
        #expect(try board.readByte(at: 0x0201_4104) == 0x80)
        #expect(throws: MachineError.self) { try board.writeByte(0, at: 0x0201_4105) }
    }
}

@Test func floppyPerpendicularPreservesPollAndAssertedIRQ() throws {
    var board = BoardRegisters(model: .m68040)
    try board.writeByte(0x80, at: 0x0200_7803)
    try board.writeByte(4, at: 0x0201_4102)
    for _ in 0..<999_999 { board.advanceMicrosecond() }
    for value: UInt8 in [0x12, 0x10] { try board.writeByte(value, at: 0x0201_4105) }
    #expect(board.interruptLevel == 0)
    board.advanceMicrosecond()
    #expect(board.interruptLevel == 3)
    for value: UInt8 in [0x12, 0xFF] {
        try board.writeByte(value, at: 0x0201_4105)
        #expect(board.interruptLevel == 3)
    }
    #expect(try board.readByte(at: 0x0201_4102) == 4)
    #expect(try board.readByte(at: 0x0201_4105) == 0)
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 0)
}

@Test func floppyPerpendicularResetDiscardsParameterPhase() throws {
    for reset in 0..<5 {
        var board = BoardRegisters(model: .m68040)
        if reset != 1 { try board.writeByte(4, at: 0x0201_4102) }
        try board.writeByte(0x12, at: 0x0201_4105)
        switch reset {
        case 0: try board.writeByte(0, at: 0x0201_4102)
        case 1: try board.writeByte(4, at: 0x0201_4102)
        case 2: try board.writeByte(0x80, at: 0x0201_4104)
        case 3: try board.writeByte(0x20, at: 0x0201_4108)
        default: board.reset()
        }
        #expect(throws: MachineError.self) { try board.writeByte(0, at: 0x0201_4105) }
        for value: UInt8 in [0x12, 0] { try board.writeByte(value, at: 0x0201_4105) }
        #expect(throws: MachineError.self) { try board.writeByte(0, at: 0x0201_4105) }
    }
}

@Test func floppyPerpendicularAbsentController() throws {
    for model in [CPUModel.m68000, .m68020, .m68030] {
        var board = BoardRegisters(model: model)
        #expect(throws: NeXTBusError(address: 0x0201_4105, write: true)) {
            try board.writeByte(0x12, at: 0x0201_4105)
        }
    }
}