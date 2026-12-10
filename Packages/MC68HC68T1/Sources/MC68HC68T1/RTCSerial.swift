// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import Foundation

/// MC68HC68T1 real-time clock behind the SCR2 serial pins; SCR2 supplies one exchange per
/// falling clock edge. The register and RAM map, the burst wrap and the BCD encoding are
/// Motorola's own, from the MC68HC68T1 data sheet (MC68HC68T1/D); how NeXT wires the chip
/// to SCR2, and what it keeps in the 32 RAM bytes, is what the ROM and NeXTSTEP read back.
/// - Commands $00–$1F/$80–$9F address the 32 RAM bytes. Bursts wrap from $1F to $00.
/// - Commands $20–$3F/$A0–$BF address the clock: time $20–$26 (seconds, minutes, hours,
///   day of week, day, month, year in BCD), alarm $28–$2A (write only), status $30,
///   clock control $31 and interrupt control $32. Bursts wrap from $32 to $20, and other
///   clock addresses read 0 and ignore writes.
/// - The clock follows host UTC time plus an offset set by guest writes. Explicit
///   time overrides support deterministic tests. The time is latched when the
///   serial interface starts.
///   The year register holds years since 1900 in BCD, the decade carrying on past 99,
///   so 2026 reads $C6.
/// - The chip's interrupt pin is not connected on this board. The alarm, periodic interrupt,
///   watchdog and power sense are latched without effect.
public struct RTCSerial {
    // Standalone chip tests start blank; a machine supplies its ROM for cold-start defaults.
    // RAM remains volatile between sessions, but reset preserves guest writes.
    private var ram = [UInt8](repeating: 0, count: 32)

    /// Cold-start RAM contents the ROM accepts without rewriting them: non-turbo
    /// monochrome, four 16 MiB page-mode banks, old RTC, CPU-board console, SCSI boot.
    /// Keep verbose power-on tests enabled rather than bypassing device diagnostics.
    /// A color board has four 8 MiB banks instead (SIMM code 1) and a
    /// turbo board four 32 MiB banks without parity (code 1 again)
    /// and the new clock chip bit. That chip itself, the MCCS1850, is not modeled yet.
    public init(rom: [UInt8]? = nil, color: Bool = false, turbo: Bool = false) {
        guard let rom else { return }
        precondition(rom.count >= 14)
        ram[0] = 0x94 // reset signature 9, allow eject
        ram[1] = 0x0F
        ram[2] = 0x40 // brightness 61, volume zero
        ram.replaceSubrange(4..<10, with: rom[8..<14])
        ram[10] = turbo ? 0x02 : color ? 0xF2 : 0xFB
        ram[11] = turbo || color ? 0x49 : 0x6D // parity flags + four 3-bit SIMM codes of 1 or 5
        ram[14] = 0x0B // power-on, extended SCSI and verbose tests; no loop
        ram[17] = turbo ? 0xA0 : 0x20 // preferred console slot zero; clock chip
        ram[18] = 0x73 // "sd", followed by ten NUL bytes
        ram[19] = 0x64
        var sum: UInt32 = 0
        for index in stride(from: 0, to: 30, by: 2) {
            sum += UInt32(ram[index]) << 8 | UInt32(ram[index + 1])
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        let checksum = UInt16(truncatingIfNeeded: ~sum)
        ram[30] = UInt8(checksum >> 8)
        ram[31] = UInt8(truncatingIfNeeded: checksum)
    }
    private enum Transfer {
        case address, read(UInt8), write(UInt8)
    }
    private var transfer = Transfer.address
    private var remainingBits = 8
    private var shift: UInt8 = 0

    private var overriddenSeconds: Int?
    /// Host seconds since 1970; assigning selects a deterministic clock instead.
    public var seconds: Int {
        get { overriddenSeconds ?? Int(Date().timeIntervalSince1970) }
        set { overriddenSeconds = newValue }
    }

    public mutating func advanceSecond() {
        if let overriddenSeconds { self.overriddenSeconds = overriddenSeconds + 1 }
    }
    private var offset = 0
    private var time = [UInt8](repeating: 0, count: 7)
    private var alarm = [UInt8](repeating: 0, count: 3)
    private var status: UInt8 = 0
    private var clockControl: UInt8 = 0x80 // RTC_Reset starts the clock.
    private var interruptControl: UInt8 = 0
    private static let start: UInt8 = 0x80

    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        case command(UInt8), powerDown

        public var description: String {
            switch self {
            case .command(let value): "Unimplemented RTC command: 0x" + String(value, radix: 16)
            case .powerDown: "RTC power down requested"
            }
        }
    }

    /// Restart the interface without changing the guest's clock adjustment.
    public mutating func reset() {
        clockControl = Self.start
        latchTime()
        resetInterface()
    }

    public mutating func resetInterface() {
        transfer = .address
        remainingBits = 8
        shift = 0
    }

    /// Chip enable rising: the time counter is frozen while the interface is active.
    public mutating func startInterface() {
        if clockControl & Self.start != 0 { latchTime() }
    }

    // MC68HC68T1/D, p. 18: one address byte, then successive eight-bit transfers.
    // Direction belongs to the transaction, not the incrementing register address.
    public mutating func exchange(_ input: Bool) throws -> Bool {
        switch transfer {
        case .address:
            let next = shift << 1 | (input ? 1 : 0)
            // Preserve the board model's rejection of unavailable extended RAM.
            if remainingBits == 1 && next & 0x60 == 0x40 { throw Unsupported.command(next) }
            shift = next
            remainingBits -= 1
            if remainingBits == 0 {
                transfer = next & 0x80 == 0 ? .read(next & 0x7F) : .write(next & 0x7F)
                remainingBits = 8
                shift = 0
            }
            return input
        case .read(let address):
            if remainingBits == 8 { shift = read(address) }
            let output = shift & 0x80 != 0
            shift <<= 1
            remainingBits -= 1
            if remainingBits == 0 {
                transfer = .read(Self.nextAddress(address))
                remainingBits = 8
            }
            return output
        case .write(let address):
            shift = shift << 1 | (input ? 1 : 0)
            remainingBits -= 1
            if remainingBits == 0 {
                try write(shift, to: address)
                transfer = .write(Self.nextAddress(address))
                remainingBits = 8
                shift = 0
            }
            return input
        }
    }

    private static func nextAddress(_ address: UInt8) -> UInt8 {
        switch address {
        case 0x1F: 0
        case 0x32: 0x20
        default: address &+ 1
        }
    }

    private mutating func read(_ address: UInt8) -> UInt8 {
        switch address {
        case 0x00...0x1F: return ram[Int(address)]
        case 0x20...0x26: return time[Int(address - 0x20)]
        case 0x30:
            let result = status & 0x5F
            status &= 0x04 // reading clears all but power sense
            return result
        case 0x31: return clockControl
        case 0x32: return interruptControl
        default: return 0
        }
    }

    private mutating func write(_ value: UInt8, to address: UInt8) throws {
        switch address {
        case 0x00...0x1F: ram[Int(address)] = value
        case 0x20...0x26:
            let masks: [UInt8] = [0xFF, 0xFF, 0xBF, 0x07, 0xFF, 0xFF, 0xFF]
            time[Int(address - 0x20)] = value & masks[Int(address - 0x20)]
            if clockControl & Self.start != 0 { setTime() }
        case 0x28...0x2A: alarm[Int(address - 0x28)] = address == 0x2A ? value & 0x3F : value
        case 0x31:
            let started = value & ~clockControl & Self.start != 0
            clockControl = value
            if started { setTime() }
        case 0x32:
            interruptControl = value
            if value & 0x40 != 0 { throw Unsupported.powerDown } // No power-down is modelled.
        default: break
        }
    }

    // MARK: BCD time

    private static func bcd(_ value: Int) -> UInt8 { UInt8((value / 10 % 10) << 4 | value % 10) }
    private static func yearBCD(_ value: Int) -> UInt8 { UInt8((value / 10 & 0xF) << 4 | value % 10) }
    private static func decimal(_ bcd: UInt8) -> Int { Int(bcd >> 4) * 10 + Int(bcd & 0xF) }

    // MC68HC68T1/D, Table 1 (p. 10): BCD hours plus separate mode and half-day fields.
    private func hourBCD(_ hour: Int) -> UInt8 {
        guard time[2] & 0x80 != 0 else { return Self.bcd(hour) }
        let dialHour = (hour + 11) % 12 + 1
        let halfDay = UInt8(hour / 12) << 5
        return 0x80 | halfDay | Self.bcd(dialHour)
    }

    private func hourValue() -> Int {
        let register = time[2]
        guard register & 0x80 != 0 else { return Self.decimal(register) }
        let dialHour = Self.decimal(register & 0x1F)
        let halfDay = Int((register >> 5) & 1)
        return dialHour % 12 + halfDay * 12
    }

    /// Days from 1970-01-01 to a proleptic Gregorian date (Howard Hinnant's algorithm).
    private static func days(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yearOfEra = y - era * 400
        let dayOfYear = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    private mutating func latchTime() {
        let seconds = seconds + offset
        let dayCount = Int((Double(seconds) / 86_400).rounded(.down))
        let secondOfDay = seconds - dayCount * 86_400
        // Inverse of days(year:month:day:).
        let shifted = dayCount + 719_468
        let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let monthIndex = (5 * dayOfYear + 2) / 153
        let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
        let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
        let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
        let weekday = ((dayCount % 7) + 7 + 4) % 7 // 1970-01-01 was a Thursday; Sunday = 0
        time = [Self.bcd(secondOfDay % 60), Self.bcd(secondOfDay / 60 % 60), hourBCD(secondOfDay / 3600),
                Self.bcd(weekday + 1), Self.bcd(day), Self.bcd(month), Self.yearBCD(year - 1900)]
    }

    /// Timing_SetUnixTimeStruct: the clock now reads the time registers' date.
    private mutating func setTime() {
        let days = Self.days(year: 1900 + Self.decimal(time[6]), month: Self.decimal(time[5]),
                             day: Self.decimal(time[4]))
        let seconds = days * 86_400 + hourValue() * 3600 + Self.decimal(time[1]) * 60 + Self.decimal(time[0])
        offset = seconds - self.seconds
    }
}
