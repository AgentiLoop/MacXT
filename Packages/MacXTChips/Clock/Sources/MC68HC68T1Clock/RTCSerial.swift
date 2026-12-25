// The Motorola MC68HC68T1 clock chip: 32 bytes of RAM and a clock behind a serial line.
//
// This file is the chip: its registers and the transfers that reach them. SerialTransfer.swift is
// the bits of a byte, ClockFace.swift the time registers and the calendar, TimeSource.swift where
// the seconds come from, and NVRAM.swift what NeXT's ROM keeps in the RAM.
//
// Manual: Motorola's data sheet MC68HC68T1/D, Rev 2 (held since 24 December 2026): Table 1
//   (the clock registers at 20h-26h and their BCD forms), "Address and Data" (RAM at 00h-1Fh;
//   a burst goes from 1Fh to 00h and from 32h to 20h), "Status Register" (30h), "Clock Control
//   Register" (31h) and "Interrupt Control Register" (32h).
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md; its section 2.1 says where the module and the data sheet part.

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
    /// Seconds of the machine's own before the chip looks at the Mac's clock again.
    public static let followTicks = TimeSource.followTicks

    private enum Address {
        static let lastOfRAM = 0x1F, time = 0x20, status = 0x30, clockControl = 0x31, interruptControl = 0x32
    }

    private enum Transfer {
        case command(IncomingByte)
        /// Nil between two bytes: the next is fetched with its first bit.
        case read(Int, OutgoingByte?)
        case write(Int, IncomingByte)
        /// A write stopped the machine: nothing more is taken.
        case stuck
    }

    var ram = ParameterRAM()
    private var face = ClockFace()
    private var clockControl: UInt8 = 0x80
    private var interruptControl: UInt8 = 0
    /// Only its "interrupt true" bit is ever set.
    private var status: UInt8 = 0
    /// D3 of the status register: "one of the three interrupts (power sense, alarm, or clock) is
    /// valid" (data sheet, "Status Register").
    private static let interruptTrue: UInt8 = 0x08

    private var source = TimeSource.host
    /// What the guest's time is ahead of the source's.
    private var offset = 0
    private var transfer = Transfer.command(IncomingByte())

    /// A chip whose RAM is blank.
    public init() {}

    // MARK: The host's side

    /// The chip's 32 RAM bytes as they stand, to keep between runs.
    /// Setting takes exactly 32 bytes and keeps them as given; anything else is ignored.
    public var clockRAM: [UInt8] {
        get { ram.bytes }
        set { if newValue.count == ParameterRAM.count { ram.bytes = newValue } }
    }

    public var seconds: Int {
        get { source.seconds }
        set { source = .fixed(newValue) }
    }

    public mutating func advanceSecond() { source.advanceSecond() }

    /// The keyboard's Power key, which is wired to this chip. NeXT's kernel takes any interrupt of it
    /// for that (`_rtc_intr`: on this chip, whose status has D7 clear, it reads the status and looks
    /// at no bit). Which of the chip's three sources the key is on NeXT's board no document held
    /// says, and NeXT's software clears all three enables (32h := 0), so "interrupt true" is set and
    /// none of the three bits beside it [assumed].
    public mutating func pressPowerKey() { status |= Self.interruptTrue }

    /// The interrupt pin: until the status is read ("The status register must be read to reset the
    /// interrupt output", data sheet, INT pin).
    public var interrupts: Bool { status & Self.interruptTrue != 0 }

    // MARK: Time

    private var isRunning: Bool { clockControl & 0x80 != 0 }

    private mutating func latch() { face.instant = source.read() + offset }

    /// The registers were given a time: it is the guest's from now on.
    private mutating func adopt() { offset = face.instant - source.read() }

    // MARK: Registers

    private mutating func read(_ address: Int) -> UInt8 {
        switch address {
        case 0...Address.lastOfRAM: return ram.bytes[address]
        case Address.time..<(Address.time + ClockFace.count): return face[address - Address.time]
        case Address.status:
            // "All bits except the power sense bit are reset after a read" (data sheet); the
            // power sense bit is never set here.
            defer { status = 0 }
            return status
        case Address.clockControl: return clockControl
        case Address.interruptControl: return interruptControl
        default: return 0
        }
    }

    private mutating func write(_ byte: UInt8, to address: Int) throws {
        switch address {
        case 0...Address.lastOfRAM: ram.bytes[address] = byte
        case Address.time..<(Address.time + ClockFace.count):
            face[address - Address.time] = byte
            if isRunning { adopt() }
        case Address.clockControl:
            let ran = isRunning
            clockControl = byte
            if !ran && isRunning { adopt() }
        case Address.interruptControl:
            interruptControl = byte
            if byte & 0x40 != 0 { throw Unsupported.powerDown }
        default: break
        }
    }

    /// The RAM and the registers each come round again.
    private static func address(after address: Int) -> Int {
        switch address {
        case Address.lastOfRAM: return 0
        case Address.interruptControl: return Address.time
        default: return address + 1
        }
    }

    // MARK: The serial line

    /// The machine's reset. The chip has a battery and no wire for that: the clock goes on, or stays
    /// stopped, as its control register says, and the RAM is kept (MacXT2 only lets the serial line
    /// go, too). A Power key nobody answered does not wait for the next system.
    public mutating func reset() {
        status = 0
        if isRunning { latch() }
        resetInterface()
    }

    /// The chip is let go: the next bit is the first of a command.
    public mutating func resetInterface() { transfer = .command(IncomingByte()) }

    /// The chip is selected, and shows the time as it is now.
    public mutating func startInterface() { if isRunning { latch() } }

    /// One clock of the line: the bit for the chip, and the chip's in answer.
    public mutating func exchange(_ input: Bool) throws -> Bool {
        switch transfer {
        case var .command(incoming):
            if let command = incoming.take(input) {
                // $40 to $5F is the RAM of a larger chip. The last bit can be given again.
                if command & 0x60 == 0x40 { throw Unsupported.command(command) }
                let address = Int(command & 0x7F)
                transfer = command & 0x80 == 0 ? .read(address, nil) : .write(address, IncomingByte())
            } else {
                transfer = .command(incoming)
            }
        case let .read(address, begun):
            var outgoing = begun ?? OutgoingByte(read(address))
            let output = outgoing.give()
            transfer = outgoing.isGone ? .read(Self.address(after: address), nil) : .read(address, outgoing)
            return output
        case .write(let address, var incoming):
            if let byte = incoming.take(input) {
                transfer = .stuck
                try write(byte, to: address)
                transfer = .write(Self.address(after: address), incoming)
            } else {
                transfer = .write(address, incoming)
            }
        case .stuck: break
        }
        return input
    }
}
