// Clean-room Motorola MC68HC68T1 serial real-time clock with 32 bytes of RAM,
// written from CLEANROOM_SPEC.md only.

import Foundation

/// Packed binary-coded decimal helpers.
private enum BCD {
    static func encode(_ n: Int) -> UInt8 { UInt8(truncatingIfNeeded: (n / 10) << 4 | n % 10) }
    static func decode(_ b: UInt8) -> Int { Int(b >> 4) * 10 + Int(b & 0x0F) }
}

/// A proleptic Gregorian date counted from 1970-01-01.
private struct CivilDate {
    var year: Int
    var month: Int
    var day: Int

    /// Days since the epoch; fields are not validated.
    var dayNumber: Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    init(year: Int, month: Int, day: Int) {
        self.year = year; self.month = month; self.day = day
    }

    init(dayNumber: Int) {
        let z = dayNumber + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let dayOfEra = z - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let mp = (5 * dayOfYear + 2) / 153
        day = dayOfYear - (153 * mp + 2) / 5 + 1
        month = mp < 10 ? mp + 3 : mp - 9
        year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
    }
}

/// Where the serial interface is in a transfer.
private enum Phase {
    case command
    case reading(UInt8)
    case writing(UInt8)
}

public struct RTCSerial {
    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        case command(UInt8)
        case powerDown

        public var description: String {
            switch self {
            case .command(let c): return "Unimplemented RTC command: 0x" + String(c, radix: 16)
            case .powerDown: return "RTC power down requested"
            }
        }
    }

    private static let start: UInt8 = 0x80
    private static let timeMasks: [UInt8] = [0xFF, 0xFF, 0xBF, 0x07, 0xFF, 0xFF, 0xFF]

    private var ram = [UInt8](repeating: 0, count: 32)
    /// seconds, minutes, hours, day of week, date, month, year
    private var time = [UInt8](repeating: 0, count: 7)
    private var latchedSecond: Int?
    private var status: UInt8 = 0
    private var clockControl: UInt8 = 0x80
    private var interruptControl: UInt8 = 0
    private var offset = 0
    private var override: Int?

    private var phase = Phase.command
    private var bitsLeft = 8
    private var shifter: UInt8 = 0

    public init(rom: [UInt8]? = nil, color: Bool = false, turbo: Bool = false) {
        guard let rom else { return }
        precondition(rom.count >= 14)
        let image: [Int: UInt8] = [
            0: 0x94, 1: 0x0F, 2: 0x40,
            10: turbo ? 0x02 : color ? 0xF2 : 0xFB,
            11: turbo || color ? 0x49 : 0x6D,
            14: 0x0B,
            17: turbo ? 0xA0 : 0x20,
            18: 0x73, 19: 0x64,
        ]
        for (index, value) in image { ram[index] = value }
        ram.replaceSubrange(4...9, with: rom[8...13])
        let words = stride(from: 0, to: 30, by: 2).map { UInt32(ram[$0]) << 8 | UInt32(ram[$0 + 1]) }
        let sum = words.reduce(UInt32(0)) { acc, word in
            let s = acc + word
            return (s & 0xFFFF) + (s >> 16)
        }
        let check = UInt16(truncatingIfNeeded: ~sum)
        ram[30] = UInt8(check >> 8)
        ram[31] = UInt8(check & 0xFF)
    }

    /// Host time, taken when the clock is read; the machine's ticks count on from it, so a
    /// test that times the clock against the processor sees it tick at least at the machine's
    /// pace, and never behind the Mac.
    private var anchor: Int?
    private var ticksSinceAnchor = 0
    /// Ticks after which a read takes host time again: the clock never strays further from
    /// the Mac's than the machine runs ahead in this many of its seconds.
    public static let followTicks = 8

    private static var hostSeconds: Int { Int(Date().timeIntervalSince1970) }

    public var seconds: Int {
        get {
            if let override { return override }
            let host = Self.hostSeconds
            guard let anchor, ticksSinceAnchor < Self.followTicks else { return host }
            // Never behind the Mac: a paused or slow machine still shows the right time.
            return max(host, anchor + ticksSinceAnchor)
        }
        set { override = newValue }
    }

    /// The time a read sees: re-taken from the host once the last anchor is old.
    private mutating func readSeconds() -> Int {
        if override == nil, anchor == nil || ticksSinceAnchor >= Self.followTicks {
            anchor = Self.hostSeconds
            ticksSinceAnchor = 0
        }
        return seconds
    }

    /// One second of the machine's clock.
    public mutating func advanceSecond() {
        if let now = override { override = now + 1 } else { ticksSinceAnchor += 1 }
    }

    // MARK: Interface control

    public mutating func reset() {
        clockControl = Self.start
        latch()
        resetInterface()
    }

    public mutating func resetInterface() {
        phase = .command
        bitsLeft = 8
        shifter = 0
    }

    public mutating func startInterface() {
        if running { latch() }
    }

    public mutating func exchange(_ input: Bool) throws -> Bool {
        let bit: UInt8 = input ? 1 : 0
        switch phase {
        case .command:
            let next = shifter << 1 | bit
            if bitsLeft == 1 && next & 0x60 == 0x40 { throw Unsupported.command(next) }
            shifter = next
            bitsLeft -= 1
            if bitsLeft == 0 {
                let address = next & 0x7F
                phase = next & 0x80 == 0 ? .reading(address) : .writing(address)
                bitsLeft = 8
                shifter = 0
            }
            return input

        case .reading(let address):
            if bitsLeft == 8 { shifter = read(address) }
            let out = shifter & 0x80 != 0
            shifter <<= 1
            bitsLeft -= 1
            if bitsLeft == 0 { advance(from: address) }
            return out

        case .writing(let address):
            shifter = shifter << 1 | bit
            bitsLeft -= 1
            if bitsLeft == 0 {
                try write(shifter, to: address)
                advance(from: address)
            }
            return input
        }
    }

    /// Move to the next burst address, keeping the transfer direction.
    private mutating func advance(from address: UInt8) {
        let next: UInt8
        switch address {
        case 0x1F: next = 0x00
        case 0x32: next = 0x20
        default: next = address &+ 1
        }
        if case .writing = phase { phase = .writing(next) } else { phase = .reading(next) }
        bitsLeft = 8
        shifter = 0
    }

    // MARK: Register map

    private var running: Bool { clockControl & Self.start != 0 }

    private mutating func read(_ address: UInt8) -> UInt8 {
        switch address {
        case 0x00...0x1F: return ram[Int(address)]
        case 0x20...0x26: return time[Int(address - 0x20)]
        case 0x30:
            let value = status & 0x5F
            status &= 0x04
            return value
        case 0x31: return clockControl
        case 0x32: return interruptControl
        default: return 0
        }
    }

    private mutating func write(_ value: UInt8, to address: UInt8) throws {
        switch address {
        case 0x00...0x1F:
            ram[Int(address)] = value
        case 0x20...0x26:
            let index = Int(address - 0x20)
            time[index] = value & Self.timeMasks[index]
            latchedSecond = nil
            if running { adoptGuestTime() }
        case 0x31:
            let starting = value & Self.start != 0 && !running
            clockControl = value
            if starting { adoptGuestTime() }
        case 0x32:
            interruptControl = value
            if value & 0x40 != 0 { throw Unsupported.powerDown }
        default:
            break
        }
    }

    // MARK: Time keeping

    private var twelveHour: Bool { time[2] & 0x80 != 0 }

    private func encodeHour(_ h: Int) -> UInt8 {
        guard twelveHour else { return BCD.encode(h) }
        let pm: UInt8 = h >= 12 ? 0x20 : 0
        return 0x80 | pm | BCD.encode((h + 11) % 12 + 1)
    }

    private var decodedHour: Int {
        guard twelveHour else { return BCD.decode(time[2]) }
        return BCD.decode(time[2] & 0x1F) % 12 + (time[2] & 0x20 != 0 ? 12 : 0)
    }

    /// The guest wrote a time: remember how far it is from the host clock.
    private mutating func adoptGuestTime() {
        let date = CivilDate(year: 1900 + BCD.decode(time[6]),
                             month: BCD.decode(time[5]),
                             day: BCD.decode(time[4]))
        let clock = (decodedHour * 60 + BCD.decode(time[1])) * 60 + BCD.decode(time[0])
        offset = date.dayNumber * 86_400 + clock - readSeconds()
    }

    /// Copy the current time into the registers.
    private mutating func latch() {
        let s = readSeconds() + offset
        guard latchedSecond != s else { return }
        latchedSecond = s
        var days = s / 86_400
        if days * 86_400 > s { days -= 1 }
        let secondOfDay = s - days * 86_400
        let date = CivilDate(dayNumber: days)
        let weekday = (days % 7 + 7 + 4) % 7
        let sinceCentury = date.year - 1900

        time[0] = BCD.encode(secondOfDay % 60)
        time[1] = BCD.encode(secondOfDay / 60 % 60)
        time[2] = encodeHour(secondOfDay / 3600)
        time[3] = BCD.encode(weekday + 1)
        time[4] = BCD.encode(date.day)
        time[5] = BCD.encode(date.month)
        time[6] = UInt8(truncatingIfNeeded: (sinceCentury / 10) & 0x0F) << 4
            | UInt8(truncatingIfNeeded: sinceCentury % 10)
    }
}
