import Testing
import Z8530

private func write(_ chip: inout SCC, _ register: UInt8, _ value: UInt8, channel: Int) throws {
    try chip.controlWrite(channel, register > 7 ? 0x08 | (register - 8) : register)
    try chip.controlWrite(channel, value)
}

private func read(_ chip: inout SCC, _ register: UInt8, channel: Int) throws -> UInt8 {
    try chip.controlWrite(channel, register > 7 ? 0x08 | (register - 8) : register)
    return chip.controlRead(channel)
}

/// The table of CLEANROOM_II.md, 4.7: the sources that can arise here, highest first, and the vector
/// in both forms as each is taken away.
@Test func theVectorNamesTheHighestSource() throws {
    var chip = SCC()
    for channel in 0..<2 {
        try write(&chip, 1, 0x12, channel: channel)
        try write(&chip, 14, 0x10, channel: channel)
        try write(&chip, 3, 0x01, channel: channel)
    }
    try write(&chip, 2, 0x7F, channel: 0)
    try write(&chip, 2, 0x81, channel: 1)                   // the one vector, through either channel
    chip.send(0, 1)
    chip.send(1, 2)
    let steps: [(pending: UInt8, low: UInt8, high: UInt8)] = [
        (0x36, 0x0C, 0x30), (0x16, 0x08, 0x10), (0x06, 0x04, 0x20), (0x02, 0x00, 0x00), (0x00, 0x06, 0x60)
    ]
    for (index, step) in steps.enumerated() {
        #expect(try read(&chip, 3, channel: 0) == step.pending)
        #expect(try read(&chip, 3, channel: 1) == 0)
        for (master, code) in [(UInt8(0x08), step.low), (0x18, step.high)] {
            try write(&chip, 9, master, channel: index % 2)
            #expect(try read(&chip, 2, channel: 1) == 0x81 | code)
            #expect(chip.interruptRequest == (step.pending != 0))
        }
        #expect(try read(&chip, 2, channel: 0) == 0x81)
        switch index {
        case 0: #expect(chip.dataRead(0) == 1)
        case 1: try chip.controlWrite(0, 0x28)
        case 2: #expect(chip.dataRead(1) == 2)
        case 3: try chip.controlWrite(1, 0x28)
        default: break
        }
    }
}

/// What each reset leaves: the time constant and the vector; not the loop, WR1 or WR15.
@Test func resetsLeaveTheTimeConstant() throws {
    for command: UInt8 in [0x80, 0x40, 0xC0] {
        var chip = SCC()
        for channel in 0..<2 {
            for (register, value) in [(1, 0x12), (3, 0x01), (12, 0x34), (13, 0x56), (14, 0x10), (15, 0x02)] as [(UInt8, UInt8)] {
                try write(&chip, register, value, channel: channel)
            }
            chip.send(channel, 9)
        }
        try write(&chip, 9, command | 0x08, channel: 0)
        for channel in 0..<2 {
            let wasReset = command & (channel == 0 ? 0x80 : 0x40) != 0
            #expect(try read(&chip, 12, channel: channel) == 0x34 && read(&chip, 13, channel: channel) == 0x56)
            #expect(try read(&chip, 15, channel: channel) == (wasReset ? 0xF8 : 0x02))
            #expect(try read(&chip, 0, channel: channel) == (wasReset ? 0x44 : 0x45))
        }
        #expect(chip.interruptRequest == (command != 0xC0))
    }
}

/// A register that cannot be read gives 0, and the pointer goes back.
@Test func registersThatAreNotThereReadZero() throws {
    var chip = SCC()
    for register: UInt8 in [4, 5, 6, 7, 9, 10, 11, 14] {
        try write(&chip, register, 0x15, channel: 0)
        #expect(try read(&chip, register, channel: 0) == 0)
        #expect(chip.controlRead(0) == 0x44)
    }
}
