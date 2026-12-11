import MC68HC68T1
import Foundation
import Testing
@testable import MacXT

private func rtcByte(_ value: UInt8, rtc: inout RTCSerial) throws -> UInt8 {
    var result: UInt8 = 0
    for bit in (0..<8).reversed() {
        result = (result << 1) | (try rtc.exchange(value & (1 << bit) != 0) ? 1 : 0)
    }
    return result
}

@Test func rtcRAMAllAddressesAndValues() throws {
    var rtc = RTCSerial()
    for address in UInt8(0)..<32 {
        for value in UInt16(0)...255 {
            rtc.resetInterface()
            _ = try rtcByte(0x80 | address, rtc: &rtc)
            _ = try rtcByte(UInt8(value), rtc: &rtc)
            rtc.resetInterface()
            _ = try rtcByte(address, rtc: &rtc)
            #expect(try rtcByte(0, rtc: &rtc) == UInt8(value))
        }
    }
}

@Test func rtcBurstWrapsAndRejectsMissingRAM() throws {
    var rtc = RTCSerial()
    _ = try rtcByte(0x80, rtc: &rtc)
    for value in UInt8(0)..<32 { _ = try rtcByte(value ^ 0xA5, rtc: &rtc) }
    _ = try rtcByte(0x11, rtc: &rtc) // wraps to $00
    rtc.resetInterface()
    _ = try rtcByte(0, rtc: &rtc)
    #expect(try rtcByte(0xFF, rtc: &rtc) == 0x11)
    for value in UInt8(1)..<32 { #expect(try rtcByte(0xFF, rtc: &rtc) == value ^ 0xA5) }
    #expect(try rtcByte(0xFF, rtc: &rtc) == 0x11)
    for command in UInt16(0)...255 where command & 0x60 == 0x40 {
        rtc.resetInterface()
        #expect(throws: RTCSerial.Unsupported.self) { try rtcByte(UInt8(command), rtc: &rtc) }
    }
}

// Host UTC time in BCD, the year as years since 1900 with the decade carrying past 99.
@Test func rtcClockReadsHostTimeAndAcceptsWrites() throws {
    var rtc = RTCSerial()
    rtc.seconds = 1_796_304_645 // 2026-12-03 13:30:45 UTC, a Thursday
    rtc.reset()
    rtc.startInterface()
    _ = try rtcByte(0x20, rtc: &rtc)
    var registers: [UInt8] = []
    for _ in 0..<7 { registers.append(try rtcByte(0, rtc: &rtc)) }
    #expect(registers == [0x45, 0x30, 0x13, 0x05, 0x03, 0x12, 0xC6])
    rtc.resetInterface()
    _ = try rtcByte(0x30, rtc: &rtc)
    #expect(try rtcByte(0, rtc: &rtc) == 0)    // status: MC68HC68T1, nothing pending
    #expect(try rtcByte(0, rtc: &rtc) == 0x80) // clock control: started
    #expect(try rtcByte(0, rtc: &rtc) == 0)    // interrupt control
    #expect(try rtcByte(0, rtc: &rtc) == 0x45) // burst wraps from $32 to $20

    // Set 1988-07-02 23:59:58 (year 88), then let ten host seconds pass.
    rtc.resetInterface()
    _ = try rtcByte(0xA0, rtc: &rtc)
    for value: UInt8 in [0x58, 0x59, 0x23, 0x07, 0x02, 0x07, 0x88] { _ = try rtcByte(value, rtc: &rtc) }
    rtc.seconds = 1_796_304_655
    rtc.resetInterface()
    rtc.startInterface()
    _ = try rtcByte(0x20, rtc: &rtc)
    registers = []
    for _ in 0..<7 { registers.append(try rtcByte(0, rtc: &rtc)) }
    #expect(registers == [0x08, 0x00, 0x00, 0x01, 0x03, 0x07, 0x88])

    // 12-hour mode reports 1 PM as $A1.
    rtc.seconds = 1_796_304_645
    rtc.reset()
    rtc.startInterface()
    rtc.resetInterface()
    _ = try rtcByte(0xA2, rtc: &rtc)
    _ = try rtcByte(0x81, rtc: &rtc) // 12-hour mode, 1 AM
    rtc.seconds = 1_796_304_645 + 12 * 3600
    rtc.resetInterface()
    rtc.startInterface()
    _ = try rtcByte(0x22, rtc: &rtc)
    #expect(try rtcByte(0, rtc: &rtc) == 0xA1)

    rtc.resetInterface()
    _ = try rtcByte(0xB2, rtc: &rtc)
    #expect(throws: RTCSerial.Unsupported.powerDown) { try rtcByte(0x40, rtc: &rtc) }
}

// Motorola MC68HC68T1/D, Table 1: explicit valid hour encodings, including noon/midnight.
@Test func rtcEveryHourEncodingAndWrite() throws {
    let twelve: [UInt8] = [0x92, 0x81, 0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x90, 0x91,
                           0xB2, 0xA1, 0xA2, 0xA3, 0xA4, 0xA5, 0xA6, 0xA7, 0xA8, 0xA9, 0xB0, 0xB1]
    let twentyFour: [UInt8] = [0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0x07, 0x08, 0x09, 0x10, 0x11,
                               0x12, 0x13, 0x14, 0x15, 0x16, 0x17, 0x18, 0x19, 0x20, 0x21, 0x22, 0x23]
    for encodings in [twelve, twentyFour] {
        for hour in 0..<24 {
            var rtc = RTCSerial()
            rtc.seconds = 0
            rtc.reset()
            _ = try rtcByte(0xB1, rtc: &rtc)
            _ = try rtcByte(0, rtc: &rtc) // Stop while loading a complete date.
            rtc.resetInterface()
            _ = try rtcByte(0xA0, rtc: &rtc)
            for byte: UInt8 in [0, 0, encodings[hour], 5, 1, 1, 0x70] {
                _ = try rtcByte(byte, rtc: &rtc)
            }
            rtc.resetInterface()
            _ = try rtcByte(0xB1, rtc: &rtc)
            _ = try rtcByte(0x80, rtc: &rtc)
            for elapsed in 0...24 {
                rtc.seconds = elapsed * 3600
                rtc.resetInterface()
                rtc.startInterface()
                _ = try rtcByte(0x22, rtc: &rtc)
                #expect(try rtcByte(0, rtc: &rtc) == encodings[(hour + elapsed) % 24])
                _ = try rtcByte(0, rtc: &rtc) // Day of week.
                #expect(try rtcByte(0, rtc: &rtc) == UInt8(1 + (hour + elapsed) / 24))
            }
        }
    }
}

@Test func rtcClockBurstWriteKeepsDirectionAcrossWrap() throws {
    var rtc = RTCSerial()
    rtc.seconds = 0
    rtc.reset()
    _ = try rtcByte(0xB1, rtc: &rtc)
    _ = try rtcByte(0, rtc: &rtc) // Stop clock.
    _ = try rtcByte(0, rtc: &rtc) // Interrupt control, then wrap to seconds.
    _ = try rtcByte(0x42, rtc: &rtc)
    _ = try rtcByte(0x17, rtc: &rtc)
    rtc.resetInterface()
    _ = try rtcByte(0x20, rtc: &rtc)
    #expect(try rtcByte(0, rtc: &rtc) == 0x42)
    #expect(try rtcByte(0, rtc: &rtc) == 0x17)
}

@Test(arguments: [1969, 1970, 2038, 2060, 2999, 3000, 3001])
func rtcResetPreservesYear(year: Int) throws {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
    let date = try #require(calendar.date(from: DateComponents(year: year, month: 7, day: 2, hour: 13, minute: 30, second: 45)))
    var rtc = RTCSerial()
    rtc.seconds = Int(date.timeIntervalSince1970)
    let weekday = UInt8(calendar.component(.weekday, from: date))
    let encodedYear = UInt8(((year - 1900) / 10 & 0xF) << 4 | (year - 1900) % 10)
    for _ in 0..<2 {
        rtc.reset()
        rtc.startInterface()
        _ = try rtcByte(0x20, rtc: &rtc)
        var registers: [UInt8] = []
        for _ in 0..<7 { registers.append(try rtcByte(0, rtc: &rtc)) }
        #expect(registers == [0x45, 0x30, 0x13, weekday, 0x02, 0x07, encodedYear])
    }
}

@Test func rtcUsesLiveHostClock() async throws {
    var rtc = RTCSerial()
    let initial = rtc.seconds
    for _ in 0..<100 { rtc.advanceSecond() }
    let before = Int(Date().timeIntervalSince1970)
    rtc.reset()
    rtc.startInterface()
    let after = Int(Date().timeIntervalSince1970)
    _ = try rtcByte(0x20, rtc: &rtc)
    var registers: [UInt8] = []
    for _ in 0..<7 { registers.append(try rtcByte(0, rtc: &rtc)) }
    var matches = false
    for seconds in before...after {
        var reference = RTCSerial()
        reference.seconds = seconds
        reference.reset()
        _ = try rtcByte(0x20, rtc: &reference)
        var expected: [UInt8] = []
        for _ in 0..<7 { expected.append(try rtcByte(0, rtc: &reference)) }
        matches = matches || registers == expected
    }
    #expect(matches)
    try await Task.sleep(for: .milliseconds(1100))
    let hostBefore = Int(Date().timeIntervalSince1970)
    let current = rtc.seconds
    let hostAfter = Int(Date().timeIntervalSince1970)
    #expect(current > initial)
    #expect((hostBefore...hostAfter).contains(current))
}

@Test func rtcGuestOffsetSurvivesResetAndLatches() throws {
    var rtc = RTCSerial()
    rtc.seconds = 1_796_304_645
    rtc.reset()
    _ = try rtcByte(0xA0, rtc: &rtc)
    for value: UInt8 in [0x58, 0x59, 0x23, 0x07, 0x02, 0x07, 0x88] {
        _ = try rtcByte(value, rtc: &rtc)
    }
    rtc.reset()
    rtc.startInterface()
    for _ in 0..<10 { rtc.advanceSecond() }
    _ = try rtcByte(0x20, rtc: &rtc)
    #expect(try rtcByte(0, rtc: &rtc) == 0x58)
    rtc.reset()
    _ = try rtcByte(0x20, rtc: &rtc)
    var registers: [UInt8] = []
    for _ in 0..<7 { registers.append(try rtcByte(0, rtc: &rtc)) }
    #expect(registers == [0x08, 0x00, 0x00, 0x01, 0x03, 0x07, 0x88])
}

@Test func rtcPartialWritesAreDiscarded() throws {
    var rtc = RTCSerial()
    _ = try rtcByte(0x80, rtc: &rtc)
    _ = try rtcByte(0xA5, rtc: &rtc)
    for count in 0..<8 {
        rtc.resetInterface()
        _ = try rtcByte(0x80, rtc: &rtc)
        for _ in 0..<count { _ = try rtc.exchange(false) }
        rtc.resetInterface()
        _ = try rtcByte(0, rtc: &rtc)
        #expect(try rtcByte(0, rtc: &rtc) == 0xA5)
        rtc.resetInterface()
        for _ in 0..<count { _ = try rtc.exchange(true) }
        rtc.resetInterface()
        _ = try rtcByte(0, rtc: &rtc)
        #expect(try rtcByte(0, rtc: &rtc) == 0xA5)
    }
}

private func rtcROM(_ program: [UInt8] = [0x4E, 0x70]) -> Data {
    var rom = Data(repeating: 0, count: 64 * 1024)
    rom.replaceSubrange(0..<8, with: [4, 1, 0, 0, 0, 0, 1, 0])
    rom.replaceSubrange(0x100..<0x100 + program.count, with: program)
    return rom
}

private func rtcPins(_ value: UInt8, width: Int, bus: inout NeXTBus) throws {
    switch width {
    case 1: try bus.writeByte(value, at: 0x0200_D002)
    case 2: try bus.writeWord(UInt16(value) << 8, at: 0x0200_D002)
    default: try bus.writeLong(UInt32(value) << 8, at: 0x0200_D000)
    }
}

private func rtcBusByte(_ value: UInt8, width: Int, bus: inout NeXTBus) throws -> UInt8 {
    var result: UInt8 = 0
    for bit in (0..<8).reversed() {
        let pins: UInt8 = 0x81 | (value & (1 << bit) != 0 ? 4 : 0)
        try rtcPins(pins | 2, width: width, bus: &bus)
        try rtcPins(pins | 2, width: width, bus: &bus) // No extra edge.
        try rtcPins(pins, width: width, bus: &bus)
        let readback = try bus.readByte(at: 0x0200_D002)
        #expect(readback & 0x83 == 0x81) // Timer route, CE and clock are preserved.
        result = (result << 1) | ((readback & 4) != 0 ? 1 : 0)
    }
    return result
}

@Test(arguments: CPUModel.allCases) func rtcSCR2WidthsAndReset(model: CPUModel) throws {
    let machine = try NeXTMachine(rom: rtcROM(), model: model)
    for width in [1, 2, 4] {
        // Clock transitions with CE low do not send command bits.
        try rtcPins(6, width: width, bus: &machine.bus)
        try rtcPins(4, width: width, bus: &machine.bus)
        _ = try rtcBusByte(0x83, width: width, bus: &machine.bus)
        _ = try rtcBusByte(0x96, width: width, bus: &machine.bus)
        try machine.reset()
        #expect(try machine.bus.readLong(at: 0x0200_D000) == 0)
        _ = try rtcBusByte(3, width: width, bus: &machine.bus)
        #expect(try rtcBusByte(0, width: width, bus: &machine.bus) == 0x96)
        try machine.run(instructions: 1) // Guest RESET aborts the burst, retains RAM.
        #expect(machine.cpu.programCounter == 0x102)
        #expect(try machine.bus.readLong(at: 0x0200_D000) == 0)
        _ = try rtcBusByte(3, width: width, bus: &machine.bus)
        #expect(try rtcBusByte(0, width: width, bus: &machine.bus) == 0x96)
        #expect(machine.bus.interruptLevel == 0)
    }
}

@Test(arguments: CPUModel.allCases) func cpuBitBangsRTC(model: CPUModel) throws {
    var program: [UInt8] = []
    func pins(_ value: UInt8) {
        program += [0x13, 0xFC, 0, value, 2, 0, 0xD0, 2] // MOVE.B #value,SCR2+2.
    }
    func byte(_ value: UInt8, sample: Bool = false) {
        for bit in (0..<8).reversed() {
            let value: UInt8 = 1 | (value & (1 << bit) != 0 ? 4 : 0)
            pins(value | 2)
            pins(value)
            if sample {
                // MOVE.B SCR2+2,RAM+bit: preserve each sampled data pin.
                program += [0x13, 0xF9, 2, 0, 0xD0, 2, 4, 0, 0, UInt8(bit)]
            }
        }
    }
    pins(0)
    byte(0x9F)
    byte(0xA6)
    pins(0)
    byte(0x1F)
    byte(0, sample: true)
    program += [0x4E, 0x72, 0x27, 0]
    let machine = try NeXTMachine(rom: rtcROM(program), model: model)
    try machine.run(instructions: 100)
    #expect(machine.cpu.isStopped && machine.instructions == 75)
    for bit in 0..<8 {
        let value = try machine.bus.readByte(at: NeXTBus.ramBase + UInt32(bit))
        #expect((value & 4 != 0) == (0xA6 & (1 << bit) != 0))
    }
}