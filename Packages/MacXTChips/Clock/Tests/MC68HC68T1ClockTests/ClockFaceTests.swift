import Foundation
import Testing
@testable import MC68HC68T1Clock

/// Every day from 1 January 1600 to the end of 2400, counted out by hand.
@Test func theCalendarCountsEveryDay() {
    var number = CalendarDay(year: 1600, month: 1, day: 1).number
    #expect(number == -135_140 && CalendarDay(year: 1970, month: 1, day: 1).number == 0)
    for year in 1600...2400 {
        let isLeap = year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
        for (month, days) in [31, isLeap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31].enumerated() {
            for day in 1...days {
                let found = CalendarDay(number: number)
                if (found.year, found.month, found.day) != (year, month + 1, day) || CalendarDay(year: year, month: month + 1, day: day).number != number {
                    Issue.record("\(year)-\(month + 1)-\(day)")
                }
                number += 1
            }
        }
    }
}

@Test func divisionRoundsDown() {
    for value in -20...20 {
        let (quotient, remainder) = value.dividedDown(by: 7)
        #expect(quotient * 7 + remainder == value && (0..<7).contains(remainder))
    }
}

@Test func aByteIsWholeAfterEightBits() {
    for value in UInt8.min...UInt8.max {
        var outgoing = OutgoingByte(value), incoming = IncomingByte(), taken: [UInt8?] = []
        for _ in 0..<8 {
            #expect(!outgoing.isGone)
            taken.append(incoming.take(outgoing.give()))
        }
        #expect(outgoing.isGone && taken == [nil, nil, nil, nil, nil, nil, nil, value])
    }
}

/// A guest can write a date that is none. Month 0 of the year 1900 is December 1899, a year before
/// the first the register can hold: it wraps round, and the machine goes on.
@Test func aDateBefore1900DoesNotStopTheMachine() throws {
    var chip = RTCSerial()
    func send(_ byte: UInt8) throws -> UInt8 {
        var answer: UInt8 = 0
        for bit in (0..<8).reversed() { answer = answer << 1 | (try chip.exchange(byte >> bit & 1 != 0) ? 1 : 0) }
        return answer
    }
    chip.seconds = 1_000_000_000
    chip.reset()
    for byte: UInt8 in [0xA0, 0x59, 0x59, 0x23, 0, 0x31, 0x00, 0x00] { _ = try send(byte) }
    chip.resetInterface()
    chip.startInterface()
    _ = try send(0x20)
    let shown = try (0..<7).map { _ in try send(0) }
    #expect(shown == [0x59, 0x59, 0x23, 0x01, 0x31, 0x12, 0xF9])    // Sunday, 31 December 1899
}
