import Testing
import Z8530

private func write(_ chip: inout SCC, _ register: UInt8, _ value: UInt8, channel: Int = 0) throws {
    try chip.controlWrite(channel, register)
    try chip.controlWrite(channel, value)
}

@Test func loopbackInterruptAndReset() throws {
    var chip = SCC()
    #expect(chip.controlRead(0) == 0x44)
    try write(&chip, 9, 0x08)
    try write(&chip, 1, 0x10)
    try write(&chip, 14, 0x10)
    try write(&chip, 3, 0x01)
    chip.send(0, 0xA5)
    #expect(chip.interruptRequest)
    #expect(chip.dataRead(0) == 0xA5)
    #expect(!chip.interruptRequest)
    chip.reset()
    #expect(chip.controlRead(0) == 0x44)
    #expect(!chip.transmitRequest)
}

@Test func dmaTransmitLoopback() throws {
    var chip = SCC()
    try write(&chip, 1, 0xC0)
    try write(&chip, 14, 0x10)
    try write(&chip, 3, 0x01)
    #expect(chip.transmitRequest)
    chip.transmitRequested(0x37)
    #expect(chip.dataRead(0) == 0x37)
}

/// WR1, bits 4 and 3: which characters interrupt, and WR0's command that asks for the next one.
@Test func receivedCharactersWaitAndInterruptAsAsked() throws {
    var chip = SCC()
    try write(&chip, 9, 0x08)
    try write(&chip, 14, 0x10)
    chip.send(0, 1)
    #expect(chip.controlRead(0) == 0x44 && chip.dataRead(0) == 0)       // the receiver is off
    try write(&chip, 3, 0x01)
    // The chip has room for three; the interrupt stands until the last is taken.
    try write(&chip, 1, 0x10)
    for byte in UInt8(1)...4 { chip.send(0, byte) }
    for byte in UInt8(1)...3 {
        #expect(chip.interruptRequest && chip.controlRead(0) == 0x45)
        #expect(chip.dataRead(0) == byte)
    }
    #expect(!chip.interruptRequest && chip.controlRead(0) == 0x44 && chip.dataRead(0) == 0)
    // On the first character only, until told to wait for another.
    try write(&chip, 1, 0x08)
    chip.send(0, 5)
    #expect(chip.interruptRequest && chip.dataRead(0) == 5 && !chip.interruptRequest)
    chip.send(0, 6)
    #expect(!chip.interruptRequest && chip.dataRead(0) == 6)
    try chip.controlWrite(0, 0x20)
    chip.send(0, 7)
    #expect(chip.interruptRequest && chip.dataRead(0) == 7)
    // Special conditions, which do not arise here, and none at all.
    for mode: UInt8 in [0x18, 0x00] {
        try write(&chip, 1, mode)
        chip.send(0, 8)
        #expect(!chip.interruptRequest && chip.dataRead(0) == 8)
    }
}
