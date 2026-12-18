import Testing
import Intel82077

/// The controller with no drive, on its own. Through a machine's bus the same behaviour is
/// checked by the application's FloppyTests, FloppyConfigureTests, FloppySpecifyTests and
/// FloppyPerpendicularTests.

private struct Rig {
    var chip = DrivelessFloppy()
    var interrupts: UInt32 = 0x0F00_0001   // other devices' bits, which must stay

    mutating func read(_ register: UInt32) throws -> UInt8 {
        try chip.read(register, interrupts: &interrupts)
    }

    mutating func write(_ value: UInt8, to register: UInt32, now: UInt64 = 0) throws {
        try chip.write(value, to: register, now: now, interrupts: &interrupts)
    }

    mutating func pass(to now: UInt64) { chip.event(now: now, interrupts: &interrupts) }

    var raised: Bool { interrupts & DrivelessFloppy.interrupt != 0 }
    var othersKept: Bool { interrupts & ~DrivelessFloppy.interrupt == 0x0F00_0001 }
}

@Test func coldRegistersSayThereIsNoDrive() throws {
    var rig = Rig()
    let cold: [(UInt32, UInt8)] = [(0, 0x02), (1, 0xC0), (2, 0), (4, 0), (5, 0), (7, 0), (8, 0x04)]
    for (register, expected) in cold {
        let value = try rig.read(register)
        #expect(value == expected, "register \(register)")
    }
    // Reading the FIFO made the controller ready for a byte.
    let status = try rig.read(4)
    #expect(status == 0x80 && rig.chip.deadline == nil && !rig.chip.pending && rig.othersKept)
}

@Test func registersTheSubsetHasNotAreRefused() throws {
    var rig = Rig()
    for register: UInt32 in [3, 6, 9, 0x100] {
        #expect(throws: DrivelessFloppy.Unsupported.register(register)) { _ = try rig.read(register) }
        #expect(throws: DrivelessFloppy.Unsupported.register(register)) { try rig.write(0, to: register) }
    }
    // The two status registers and the read-only half of the board's byte.
    for register: UInt32 in [0, 1] {
        #expect(throws: DrivelessFloppy.Unsupported.register(register)) { try rig.write(0xFF, to: register) }
    }
    // The rate register and a board byte without the reset bit are taken and change nothing.
    try rig.write(0xFF, to: 7)
    try rig.write(0xDF, to: 8)
    let after = try [0, 1, 2, 4, 8].map { try rig.read($0) }
    #expect(after == [0x02, 0xC0, 0, 0, 0x04])
    #expect("\(DrivelessFloppy.Unsupported.register(3))" == "Unimplemented floppy register 3 with no drive")
    #expect("\(DrivelessFloppy.Unsupported.command(0x08))" == "Unimplemented floppy command $08 with no drive")
    #expect("\(DrivelessFloppy.Unsupported.pretrack(1))" == "Unimplemented floppy write precompensation track 1")
}

@Test func releasingTheResetBringsThePollingInterruptASecondLater() throws {
    var rig = Rig()
    try rig.write(0x0C, to: 2, now: 500)          // reset released
    #expect(rig.chip.deadline == 1_000_500)
    let outputs = try [rig.read(2), rig.read(4)]
    #expect(outputs == [0x0C, 0x80])
    try rig.write(0x1C, to: 2, now: 900)          // no edge on bit 2: nothing restarts
    #expect(rig.chip.deadline == 1_000_500)
    rig.pass(to: 1_000_499)
    #expect(!rig.raised && !rig.chip.pending)
    rig.pass(to: 1_000_500)
    #expect(rig.raised && rig.chip.pending && rig.chip.deadline == nil && rig.othersKept)
    let pending = try [rig.read(0), rig.read(4)]
    #expect(pending == [0x82, 0x80])
    rig.pass(to: 5_000_000)                       // once only
    #expect(rig.raised)
    // Reading the FIFO takes the interrupt.
    let fifo = try rig.read(5)
    let quiet = try rig.read(0)
    #expect(fifo == 0 && quiet == 0x02 && !rig.raised && !rig.chip.pending && rig.othersKept)
    // Asserting the reset withdraws a poll that has not come yet.
    try rig.write(0x00, to: 2, now: 1_999_990)
    try rig.write(0x04, to: 2, now: 2_000_000)
    try rig.write(0x04, to: 2, now: 2_000_010)    // unchanged: not an edge
    #expect(rig.chip.deadline == 3_000_000)
    try rig.write(0x00, to: 2, now: 2_000_020)
    #expect(rig.chip.deadline == nil)
    rig.pass(to: 9_000_000)
    #expect(!rig.raised)
}

@Test func softwareResetPollsAgainAndTakesAPendingInterrupt() throws {
    var rig = Rig()
    try rig.write(0x04, to: 2, now: 0)
    rig.pass(to: 1_000_000)
    #expect(rig.raised)
    try rig.write(0x7F, to: 4, now: 1_000_100)    // bit 7 clear: nothing
    #expect(rig.raised && rig.chip.deadline == nil)
    try rig.write(0x80, to: 4, now: 1_000_200)
    #expect(!rig.raised && !rig.chip.pending && rig.chip.deadline == 2_000_200)
    let status = try rig.read(4)
    #expect(status == 0x80)
    rig.pass(to: 2_000_200)
    #expect(rig.raised)
}

@Test func specifyAndPerpendicularModeSwallowTheirParameters() throws {
    var rig = Rig()
    for byte: UInt8 in [0x03, 0xAF, 0x02, 0x12, 0x80] {
        try rig.write(byte, to: 5)
        let status = try rig.read(4)
        #expect(status == 0x80)
    }
    // Their parameters were not taken for commands; anything else is.
    for byte: UInt8 in [0x08, 0x07, 0x00, 0xAF, 0x83] {
        #expect(throws: DrivelessFloppy.Unsupported.command(byte)) { try rig.write(byte, to: 5) }
    }
    #expect(rig.chip.deadline == nil && !rig.raised)
}

@Test func configureCanTurnThePollOff() throws {
    for (parameter, polls) in [(UInt8(0x57), false), (0x10, false), (0x47, true), (0x00, true)] {
        var rig = Rig()
        try rig.write(0x04, to: 2, now: 0)
        for byte: UInt8 in [0x13, 0x00, parameter] { try rig.write(byte, to: 5) }
        #expect(rig.chip.deadline == 1_000_000)   // not before the last parameter
        try rig.write(0x00, to: 5)
        #expect((rig.chip.deadline != nil) == polls)
        rig.pass(to: 1_000_000)
        #expect(rig.raised == polls)
        // The command is over: the next byte is a command again.
        #expect(throws: DrivelessFloppy.Unsupported.command(0x00)) { try rig.write(0x00, to: 5) }
        // Turning the poll off lasts only until the next reset.
        try rig.write(0x80, to: 4, now: 2_000_000)
        #expect(rig.chip.deadline == 3_000_000)
    }
}

@Test func configureRefusesAPrecompensationTrackAndCanBeRetried() throws {
    var rig = Rig()
    try rig.write(0x04, to: 2, now: 0)
    for byte: UInt8 in [0x13, 0x00, 0x10] { try rig.write(byte, to: 5) }
    #expect(throws: DrivelessFloppy.Unsupported.pretrack(1)) { try rig.write(0x01, to: 5) }
    #expect(rig.chip.deadline == 1_000_000)       // the command did not complete
    try rig.write(0x00, to: 5)                    // the parameter again, acceptable now
    #expect(rig.chip.deadline == nil)
}

@Test func everyResetDiscardsAHalfGivenCommand() throws {
    for reset in 0..<4 {
        var rig = Rig()
        try rig.write(0x04, to: 2, now: 0)
        let partial: [[UInt8]] = [[0x13, 0x00, 0x10], [0x03, 0xAF], [0x12], [0x13]]
        for bytes in partial {
            for byte in bytes { try rig.write(byte, to: 5) }
            switch reset {
            case 0: try rig.write(0x00, to: 2, now: 10); try rig.write(0x04, to: 2, now: 20)
            case 1: try rig.write(0x80, to: 4, now: 10)
            case 2: try rig.write(0x20, to: 8, now: 10)
            default: rig.chip.reset(interrupts: &rig.interrupts)
            }
            // What follows is a command, not the missing parameter.
            #expect(throws: DrivelessFloppy.Unsupported.command(0x00)) { try rig.write(0x00, to: 5) }
        }
    }
}

@Test func boardResetKeepsOnlyTheMainStatus() throws {
    var rig = Rig()
    try rig.write(0x1C, to: 2, now: 0)
    rig.pass(to: 1_000_000)
    try rig.write(0x04, to: 4, now: 1_000_001)    // no software reset: the poll's status stays
    #expect(rig.raised)
    try rig.write(0x80, to: 4, now: 1_000_002)
    try rig.write(0xE0, to: 8, now: 1_000_003)    // the board's byte with the reset bit
    #expect(!rig.raised && !rig.chip.pending && rig.chip.deadline == nil && rig.othersKept)
    let after = try [rig.read(0), rig.read(2), rig.read(4)]
    #expect(after == [0x02, 0x00, 0x80])
    rig.pass(to: 9_000_000)
    #expect(!rig.raised)
}
