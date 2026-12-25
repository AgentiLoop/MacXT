// The seven time registers, and the instant they show. Manual: Motorola MC68HC68T1/D data sheet,
// Table 1 (seconds, minutes, hours, day of the week, date, month and year, in BCD).
// CLEANROOM_II.md, 4.4 to 4.6.

/// The registers as they stand, whatever was written to them. Instants are seconds since 1970.
struct ClockFace {
    private enum Hours {
        static let twelveHourForm: UInt8 = 0x80, afternoon: UInt8 = 0x20
    }

    private var registers = SIMD8<UInt8>()

    static let count = 7

    subscript(index: Int) -> UInt8 {
        get { registers[index] }
        // A byte reads back as it was written until the clock shows a time of its own.
        set { registers[index] = newValue }
    }

    /// Reading takes the fields as they are, valid or not; the day of the week has no say. Showing
    /// keeps the form, 12 or 24 hours, that the hours register is in.
    var instant: Int {
        get {
            let day = CalendarDay(year: 1900 + decimal(6), month: decimal(5), day: decimal(4))
            return ((day.number * 24 + hour) * 60 + decimal(1)) * 60 + decimal(0)
        }
        set {
            let (number, second) = newValue.dividedDown(by: 86_400)
            let day = CalendarDay(number: number)
            registers[0] = Self.bcd(second % 60)
            registers[1] = Self.bcd(second / 60 % 60)
            hour = second / 3600
            // 1 January 1970 was a Thursday, the fifth day.
            registers[3] = UInt8((number + 4).dividedDown(by: 7).remainder + 1)
            registers[4] = Self.bcd(day.day)
            registers[5] = Self.bcd(day.month)
            // From 2000 on the tens run past 9: 2026 is $C6. NeXT's kernel wants it so: its _rtc_get
            // ($0409EAE6) puts the byte through _bcd_to_byte ($0409E65C), ten times the high half and
            // the low half, and _tm_to_sec counts the result from 1900.
            registers[6] = Self.bcd(day.year - 1900)
        }
    }

    private var hour: Int {
        get {
            let hours = registers[2]
            guard hours & Hours.twelveHourForm != 0 else { return decimal(2) }
            return Self.decimal(hours & 0x1F) % 12 + (hours & Hours.afternoon != 0 ? 12 : 0)
        }
        set {
            if registers[2] & Hours.twelveHourForm == 0 {
                registers[2] = Self.bcd(newValue)
            } else {
                registers[2] = Hours.twelveHourForm | (newValue >= 12 ? Hours.afternoon : 0) | Self.bcd((newValue + 11) % 12 + 1)
            }
        }
    }

    private func decimal(_ index: Int) -> Int { Self.decimal(registers[index]) }
    private static func decimal(_ byte: UInt8) -> Int { Int(byte >> 4) * 10 + Int(byte & 0x0F) }

    /// The tens in the high half, as many of their bits as fit there.
    private static func bcd(_ value: Int) -> UInt8 {
        let (tens, units) = value.dividedDown(by: 10)
        return UInt8(tens & 0x0F) << 4 | UInt8(units)
    }
}

/// A day of the Gregorian calendar, carried back before its beginning. Its year is counted from
/// March, so that the odd day of a leap year is the last one.
struct CalendarDay {
    var year: Int, month: Int, day: Int

    /// Days from 1 March of the year 0 to 1 January 1970.
    private static let epoch = 719_468

    init(year: Int, month: Int, day: Int) { (self.year, self.month, self.day) = (year, month, day) }

    /// Days since 1 January 1970. Fields out of their range count on into the months and days
    /// after, or before.
    var number: Int {
        let isEarly = month <= 2
        return Self.firstDay(ofYear: isEarly ? year - 1 : year) + Self.firstDay(ofMonth: isEarly ? month + 9 : month - 3) + day - 1 - Self.epoch
    }

    init(number: Int) {
        let days = number + Self.epoch
        // The mean length of a year gives the year, or one of its neighbours.
        var year = (days * 400).dividedDown(by: 146_097).quotient
        while Self.firstDay(ofYear: year) > days { year -= 1 }
        while Self.firstDay(ofYear: year + 1) <= days { year += 1 }
        let within = days - Self.firstDay(ofYear: year)
        let month = (5 * within + 2) / 153
        let isEarly = month >= 10
        self.init(year: isEarly ? year + 1 : year, month: isEarly ? month - 9 : month + 3, day: within - Self.firstDay(ofMonth: month) + 1)
    }

    private static func firstDay(ofYear year: Int) -> Int {
        year * 365 + year.dividedDown(by: 4).quotient - year.dividedDown(by: 100).quotient + year.dividedDown(by: 400).quotient
    }

    /// March is month 0. Its five months of 31, 30, 31, 30 and 31 days come round again from
    /// August, and from January.
    private static func firstDay(ofMonth month: Int) -> Int { (153 * month + 2) / 5 }
}

extension Int {
    /// Division that rounds down, below 0 as well: the remainder is never negative.
    func dividedDown(by divisor: Int) -> (quotient: Int, remainder: Int) {
        let (quotient, remainder) = quotientAndRemainder(dividingBy: divisor)
        return remainder < 0 ? (quotient - 1, remainder + divisor) : (quotient, remainder)
    }
}
