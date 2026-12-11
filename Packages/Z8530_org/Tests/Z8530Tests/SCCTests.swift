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
    #expect(chip.transmitRequest)
    chip.transmitRequested(0x37)
    #expect(chip.dataRead(0) == 0x37)
}
