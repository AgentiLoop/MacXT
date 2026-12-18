// Manual: Motorola MC68HC68T1/D data sheet: Table 1 p. 10 (register map: RAM 00h-1Fh, clock
//   registers 20h-26h, clock control 31h, interrupt control 32h) and p. 18 (serial protocol).
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md.

import Foundation

public struct RTCSerial {
    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        case command(UInt8)
        case powerDown
        public var description: String {
            switch self {
            case let .command(byte): return "Unimplemented RTC command: 0x" + String(byte, radix: 16)
            case .powerDown: return "RTC power down requested"
            }
        }
    }
    public static let followTicks = 8
    private var ram = [UInt8](repeating: 0, count: 32)
    private var time = [UInt8](repeating: 0, count: 7)
    private var control: UInt8 = 0x80
    private var interruptControl: UInt8 = 0
    private var offset = 0
    private var fixed: Int?
    private var anchor: Int?
    private var ticks = 0
    private enum Transfer { case command, read, write, wedged }
    private var transfer = Transfer.command
    private var address = 0
    private var bits = 0
    private var shift: UInt8 = 0

    public init(rom: [UInt8]? = nil, color: Bool = false, turbo: Bool = false) {
        if let rom {
            ram[0] = 0x94; ram[1] = 0x0F; ram[2] = 0x40
            for index in 0..<6 { ram[index + 4] = rom[index + 8] }
            ram[10] = turbo ? 2 : (color ? 0xF2 : 0xFB)
            ram[11] = turbo || color ? 0x49 : 0x6D
            ram[14] = 0x0B
            ram[17] = turbo ? 0xA0 : 0x20
            ram[18] = 0x73; ram[19] = 0x64
            updateChecksum()
        }
    }

    public var verboseBoot: Bool {
        get { ram[14] & 0x08 != 0 }
        set {
            ram[14] = newValue ? ram[14] | 0x08 : ram[14] & ~0x08
            updateChecksum()
        }
    }

    /// The chip's 32 RAM bytes as they stand, checksum included, to keep between runs.
    /// Setting takes exactly 32 bytes and keeps them as given; anything else is ignored.
    public var clockRAM: [UInt8] {
        get { ram }
        set { if newValue.count == 32 { ram = newValue } }
    }

    /// The ROM's boot device, RAM bytes 18 and 19 ("sd" from the cold-start RAM): two letters.
    public var bootDrive: String {
        get { String(decoding: ram[18..<20], as: UTF8.self) }
        set {
            let letters = Array(newValue.utf8)
            precondition(letters.count == 2, "a boot drive is two letters")
            ram[18] = letters[0]; ram[19] = letters[1]
            updateChecksum()
        }
    }

    /// The ROM's whole boot command, RAM bytes 18-29: up to 11 characters and a NUL, as the
    /// ROM's `p` command stores it ("sd", "fd", "sd -s"). Longer text is not stored.
    public var bootCommand: String {
        get { String(decoding: ram[18..<30].prefix { $0 != 0 }, as: UTF8.self) }
        set {
            let letters = Array(newValue.utf8)
            guard letters.count <= 11 else { return }
            ram.replaceSubrange(18..<30, with: letters + [UInt8](repeating: 0, count: 12 - letters.count))
            updateChecksum()
        }
    }

    private mutating func updateChecksum() {
        var sum = 0
        for index in stride(from: 0, to: 30, by: 2) { sum += Int(ram[index]) * 256 + Int(ram[index + 1]) }
        while sum > 0xFFFF { sum = (sum & 0xFFFF) + (sum >> 16) }
        let checksum = UInt16(sum) ^ 0xFFFF
        ram[30] = UInt8(checksum >> 8); ram[31] = UInt8(checksum & 255)
    }

    public var seconds: Int {
        get {
            if let fixed { return fixed }
            let now = Int(Date().timeIntervalSince1970)
            if let anchor, ticks < Self.followTicks { return max(now, anchor + ticks) }
            return now
        }
        set { fixed = newValue }
    }

    public mutating func advanceSecond() {
        if let value = fixed { fixed = value + 1 } else { ticks += 1 }
    }

    private mutating func clock() -> Int {
        if fixed == nil && (anchor == nil || ticks >= Self.followTicks) {
            anchor = Int(Date().timeIntervalSince1970)
            ticks = 0
        }
        return seconds
    }

    private static func decimal(_ byte: UInt8) -> Int { Int(byte >> 4) * 10 + Int(byte & 15) }
    private static func bcd(_ value: Int) -> UInt8 { UInt8(((value / 10) & 15) * 16 + value % 10) }
    private static func floorDivide(_ value: Int, _ divisor: Int) -> Int {
        value / divisor - (value % divisor < 0 ? 1 : 0)
    }

    private mutating func adopt() {
        let month = Self.decimal(time[5])
        let year = 1900 + Self.decimal(time[6]) - (month <= 2 ? 1 : 0)
        let era = Self.floorDivide(year, 400)
        let y = year - era * 400
        let m = month + (month > 2 ? -3 : 9)
        let day = (153 * m + 2) / 5 + Self.decimal(time[4]) - 1
        let days = era * 146097 + y * 365 + y / 4 - y / 100 + day - 719468
        let hour = time[2] & 0x80 != 0
            ? Self.decimal(time[2] & 0x1F) % 12 + (time[2] & 0x20 != 0 ? 12 : 0)
            : Self.decimal(time[2])
        let instant = days * 86400 + hour * 3600 + Self.decimal(time[1]) * 60 + Self.decimal(time[0])
        offset = instant - clock()
    }

    private mutating func latch() {
        let instant = clock() + offset
        let days = Self.floorDivide(instant, 86400)
        let within = instant - days * 86400
        let z = days + 719468
        let era = Self.floorDivide(z, 146097)
        let doe = z - era * 146097
        let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let day = doy - (153 * mp + 2) / 5 + 1
        let month = mp + (mp < 10 ? 3 : -9)
        let year = yoe + era * 400 + (month <= 2 ? 1 : 0)
        let hour = within / 3600
        time[0] = Self.bcd(within % 60)
        time[1] = Self.bcd(within / 60 % 60)
        time[2] = time[2] & 0x80 == 0 ? Self.bcd(hour)
            : 0x80 | (hour >= 12 ? 0x20 : 0) | Self.bcd((hour + 11) % 12 + 1)
        time[3] = UInt8(((days + 4) % 7 + 7) % 7 + 1)
        time[4] = Self.bcd(day)
        time[5] = Self.bcd(month)
        time[6] = Self.bcd(year - 1900)
    }

    public mutating func reset() {
        control = 0x80
        latch()
        resetInterface()
    }
    public mutating func resetInterface() {
        transfer = .command
        bits = 0
        shift = 0
        address = 0
    }
    public mutating func startInterface() { if control & 0x80 != 0 { latch() } }

    private mutating func nextAddress() {
        address = address == 0x1F ? 0 : (address == 0x32 ? 0x20 : address + 1)
    }
    private func read() -> UInt8 {
        switch address {
        case 0...0x1F: return ram[address]
        case 0x20...0x26: return time[address - 0x20]
        case 0x31: return control
        case 0x32: return interruptControl
        default: return 0
        }
    }
    private mutating func write(_ byte: UInt8) throws {
        switch address {
        case 0...0x1F: ram[address] = byte
        case 0x20...0x26:
            time[address - 0x20] = byte & (address == 0x22 ? 0xBF : (address == 0x23 ? 7 : 0xFF))
            if control & 0x80 != 0 { adopt() }
        case 0x31:
            let stopped = control & 0x80 == 0
            control = byte
            if stopped && byte & 0x80 != 0 { adopt() }
        case 0x32:
            interruptControl = byte
            if byte & 0x40 != 0 { throw Unsupported.powerDown }
        default: break
        }
    }

    public mutating func exchange(_ input: Bool) throws -> Bool {
        switch transfer {
        case .command:
            let candidate = (shift << 1) | (input ? 1 : 0)
            if bits == 7 && candidate & 0x60 == 0x40 { throw Unsupported.command(candidate) }
            shift = candidate
            bits += 1
            if bits == 8 {
                address = Int(candidate & 0x7F)
                transfer = candidate & 0x80 == 0 ? .read : .write
                bits = 0
                shift = 0
            }
            return input
        case .read:
            if bits == 0 { shift = read() }
            let result = shift & 0x80 != 0
            shift <<= 1
            bits += 1
            if bits == 8 { bits = 0; nextAddress() }
            return result
        case .write:
            shift = (shift << 1) | (input ? 1 : 0)
            bits += 1
            if bits == 8 {
                transfer = .wedged
                try write(shift)
                transfer = .write
                bits = 0
                shift = 0
                nextAddress()
            }
            return input
        case .wedged: return input
        }
    }
}
