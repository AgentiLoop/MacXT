import Foundation
import Testing
@testable import MacXT

// Expected behaviour from Previous src/floppy.c 880–903 and 1213–1355 with no drive.
private func floppyROM() -> Data {
    var rom = Data(repeating: 0, count: 128 * 1024)
    rom.replaceSubrange(0..<8, with: [0x04, 0x01, 0, 0, 0, 0, 0x01, 0])
    rom.replaceSubrange(0x100..<0x104, with: [0x4E, 0x72, 0x27, 0])
    return rom
}

@Test func floppyStatusOn68040ReportsNoDrive() throws {
    var bus = try NeXTBus(rom: floppyROM(), model: .m68040)
    // The read the Rev 2.5 v66 ROM makes at $0100338C, through the $02100000 mirror.
    #expect(try bus.readByte(at: 0x0211_4108) == 0x04)
    #expect(try bus.readByte(at: 0x0201_4108) == 0x04)
    #expect(try bus.readByte(at: 0x0201_41D8) == 0x04) // mask $1E12F ignores bits 4, 6, 7
    try bus.writeByte(0xE0, at: 0x0201_4108)          // select, reset, eject: no drive
    #expect(try bus.readByte(at: 0x0201_4108) == 0x04)
    // The present 82077 exposes cold registers; command execution remains unsupported.
    #expect(try bus.readByte(at: 0x0201_4104) == 0)
    #expect(throws: MachineError.self) { try bus.readByte(at: 0x0201_4109) }
}

@Test func floppyColdRegistersAndAliases() throws {
    var bus = try NeXTBus(rom: floppyROM(), model: .m68040)
    let registers: [(UInt32, UInt8)] = [(0, 0x02), (1, 0xC0), (2, 0), (3, 3), (4, 0), (6, 0x41), (7, 0), (8, 4)]
    for (offset, expected) in registers {
        for base: UInt32 in [0x0201_4100, 0x0211_4100, 0x0201_41D0] {
            #expect(try bus.readByte(at: base + offset) == expected)
        }
    }
    #expect(try bus.readLong(at: 0x0201_4100) == 0x02C0_0003)
    for offset: UInt32 in [0, 1, 3, 5, 6] {
        #expect(throws: MachineError.self) { try bus.writeByte(0xFF, at: 0x0201_4100 + offset) }
    }
    try bus.writeByte(0xE0, at: 0x0201_4108)
    for (offset, expected) in registers {
        #expect(try bus.readByte(at: 0x0201_4100 + offset) == expected)
    }
    for address: UInt32 in [0x0201_4105, 0x0211_4105, 0x0201_41D5] {
        #expect(try bus.readByte(at: address) == 0)
        #expect(try bus.readByte(at: 0x0201_4104) == 0x80)
    }
    // Both controller and machine reset preserve MSR in the reference.
    try bus.writeByte(0x20, at: 0x0201_4108)
    #expect(try bus.readByte(at: 0x0201_4104) == 0x80)
    let machine = try NeXTMachine(rom: floppyROM(), model: .m68040)
    #expect(try machine.bus.readByte(at: 0x0201_4105) == 0)
    #expect(try machine.bus.readByte(at: 0x0201_4104) == 0x80)
    try machine.reset()
    #expect(try machine.bus.readByte(at: 0x0201_4104) == 0x80)
    #expect(try machine.bus.readLong(at: 0x0201_4100) == 0x02C0_0003)
}

@Test(arguments: [CPUModel.m68000, .m68020, .m68030])
func floppyAbsentOnCube030(model: CPUModel) throws {
    var bus = try NeXTBus(rom: floppyROM(), model: model)
    #expect(try bus.readByte(at: 0x0201_4108) == 0)
    try bus.writeByte(0xE0, at: 0x0201_4108)
    for address: UInt32 in [0x0201_4100, 0x0201_4102, 0x0201_4104, 0x0201_4107] {
        #expect(throws: NeXTBusError(address: address, write: false)) { try bus.readByte(at: address) }
        #expect(throws: NeXTBusError(address: address, write: true)) { try bus.writeByte(0, at: address) }
    }
}

@Test func floppyDORPollEdgesAndAcknowledgement() throws {
    var board = BoardRegisters(model: .m68040)
    try board.writeByte(0x80, at: 0x0200_7803)
    try board.writeByte(0xFF, at: 0x0201_41D2)
    #expect(try board.readByte(at: 0x0201_4102) == 0x0F)
    #expect(try board.readByte(at: 0x0201_4104) == 0x80)
    for _ in 0..<999_999 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 0)
    // No reset edge: changing select/motor/DMA bits must not restart the timer.
    try board.writeByte(4, at: 0x0201_4102)
    board.advanceMicrosecond()
    #expect(board.interruptLevel == 3)
    #expect(try board.readByte(at: 0x0201_4100) == 0x82)
    #expect(try board.readByte(at: 0x0200_7003) & 0x80 != 0)
    try board.writeByte(0, at: 0x0200_7803)
    #expect(board.interruptLevel == 0)
    try board.writeByte(0x80, at: 0x0200_7803)
    #expect(board.interruptLevel == 3)
    #expect(try board.readByte(at: 0x0201_41D5) == 0)
    #expect(try board.readByte(at: 0x0201_4100) == 2)
    #expect(board.interruptLevel == 0)
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 0) // one shot
    try board.writeByte(0, at: 0x0201_4102)
    try board.writeByte(4, at: 0x0201_4102)
    for _ in 0..<500_000 { board.advanceMicrosecond() }
    try board.writeByte(0, at: 0x0201_4102)
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 0) // assertion cancels pending poll
}

@Test func floppyDSRResetRestartsPollWithoutChangingDOR() throws {
    var board = BoardRegisters(model: .m68040)
    try board.writeByte(0x80, at: 0x0200_7803)
    try board.writeByte(0x0B, at: 0x0201_4102) // reset held low
    for value: UInt8 in [0, 1, 2, 3, 0x3F, 0x40, 0x7F] {
        try board.writeByte(value, at: 0x0201_4104)
        #expect(try board.readByte(at: 0x0201_4104) == 0) // MSR, not DSR
    }
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 0)
    try board.writeByte(0x83, at: 0x0201_41D4)
    #expect(try board.readByte(at: 0x0201_4102) == 0x0B)
    #expect(try board.readByte(at: 0x0201_4104) == 0x80)
    for _ in 0..<500_000 { board.advanceMicrosecond() }
    try board.writeByte(0x83, at: 0x0201_4104) // same value restarts deadline
    for _ in 0..<999_999 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 0)
    try board.writeByte(2, at: 0x0201_4104) // ordinary write leaves deadline alone
    board.advanceMicrosecond()
    #expect(board.interruptLevel == 3)
    try board.writeByte(0, at: 0x0201_4104)
    #expect(board.interruptLevel == 3) // rate write does not acknowledge
    try board.writeByte(0x80, at: 0x0201_4104)
    #expect(board.interruptLevel == 0)
    #expect(try board.readByte(at: 0x0201_4100) == 2)
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 3)
    #expect(try board.readByte(at: 0x0201_4105) == 0)
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 0)
}

@Test func floppyDSRResetCancellationAndBusAlias() throws {
    for reset in 0..<3 {
        var board = BoardRegisters(model: .m68040)
        try board.writeByte(4, at: 0x0201_4102)
        try board.writeByte(0x80, at: 0x0201_4104)
        switch reset {
        case 0: try board.writeByte(0, at: 0x0201_4102)
        case 1: try board.writeByte(0x20, at: 0x0201_4108)
        default: board.reset()
        }
        try board.writeByte(0x80, at: 0x0200_7803)
        for _ in 0..<1_000_000 { board.advanceMicrosecond() }
        #expect(board.interruptLevel == 0)
    }
    var bus = try NeXTBus(rom: floppyROM(), model: .m68040)
    try bus.writeByte(0x83, at: 0x0211_4104)
    #expect(try bus.readByte(at: 0x0201_41D4) == 0x80)
    #expect(try bus.readByte(at: 0x0201_4102) == 0)
}

@Test func floppyCCRPreservesReadRegistersAndResetState() throws {
    var bus = try NeXTBus(rom: floppyROM(), model: .m68040)
    for address: UInt32 in [0x0201_4107, 0x0211_4107, 0x0201_41D7] {
        for value: UInt8 in [0, 1, 2, 3, 0x80, 0xFF] {
            try bus.writeByte(value, at: address)
            #expect(try bus.readByte(at: address) == 0) // DIR, not CCR
            #expect(try bus.readByte(at: 0x0201_4102) == 0)
            #expect(try bus.readByte(at: 0x0201_4104) == 0)
        }
    }
    var board = BoardRegisters(model: .m68040)
    try board.writeByte(0x80, at: 0x0200_7803)
    try board.writeByte(0xFF, at: 0x0201_4107)
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 0) // CCR bit 7 is not DSR reset
    try board.writeByte(0x0D, at: 0x0201_4102)
    for _ in 0..<999_999 { board.advanceMicrosecond() }
    try board.writeByte(0xFF, at: 0x0201_41D7)
    board.advanceMicrosecond()
    #expect(board.interruptLevel == 3) // pending deadline unchanged
    try board.writeByte(0, at: 0x0201_4107)
    #expect(board.interruptLevel == 3) // not acknowledged
    #expect(try board.readByte(at: 0x0201_4102) == 0x0D)
    #expect(try board.readByte(at: 0x0201_4104) == 0x80)
    #expect(try board.readByte(at: 0x0201_4107) == 0)
    #expect(try board.readByte(at: 0x0201_4105) == 0)
    for _ in 0..<1_000_000 { board.advanceMicrosecond() }
    #expect(board.interruptLevel == 0) // CCR did not schedule another poll
}


@Test func floppyDORExternalAndMachineReset() throws {
    var board = BoardRegisters(model: .m68040)
    for machineReset in [false, true] {
        try board.writeByte(0x80, at: 0x0200_7803)
        try board.writeByte(0xFD, at: 0x0201_4102)
        for _ in 0..<1_000_000 { board.advanceMicrosecond() }
        #expect(board.interruptLevel == 3)
        if machineReset { board.reset() }
        else { try board.writeByte(0x20, at: 0x0201_4108) }
        #expect(try board.readByte(at: 0x0201_4102) == 0)
        #expect(try board.readByte(at: 0x0201_4100) == 2)
        #expect(try board.readByte(at: 0x0201_4104) == 0x80)
        #expect(board.interruptLevel == 0)
        try board.writeByte(4, at: 0x0201_4102)
        if machineReset { board.reset() }
        else { try board.writeByte(0x20, at: 0x0201_4108) }
        try board.writeByte(0x80, at: 0x0200_7803)
        for _ in 0..<1_000_000 { board.advanceMicrosecond() }
        #expect(board.interruptLevel == 0)
    }
    var bus = try NeXTBus(rom: floppyROM(), model: .m68040)
    try bus.writeByte(0xFB, at: 0x0211_4102)
    #expect(try bus.readByte(at: 0x0201_41D2) == 0x0B)
}
