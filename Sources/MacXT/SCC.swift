/// Z8530 SCC register subset at $02018000: channel B/A control, B/A data, clock select.
/// Reset state follows Zilog's register tables; the remaining register subset models
/// what NeXTSTEP drives. Addresses are NetBSD's cpu.h ($02018000, clock at +4).
/// The decode mask
/// $1E1FF repeats the registers every $200 bytes through $02019FFF. Transmitted bytes
/// go nowhere unless local loopback (WR14 bit 4) returns them; a send is delayed by
/// 50 CPU cycles, here it completes at once. Of DMA request mode only channel A's
/// transmit request is modeled; the serial-port tablet is not.
struct SCC {
    enum Unsupported: Error, CustomStringConvertible {
        case dmaRequest
        var description: String { "Unimplemented SCC DMA request mode (WR1 bit 7)" }
    }

    // Interrupt status bit, named in NetBSD's next68k/include/cpu.h.
    static let interrupt: UInt32 = 0x0002_0000

    private var read = [[UInt8]](repeating: [UInt8](repeating: 0, count: 16), count: 2)
    private var write = [[UInt8]](repeating: [UInt8](repeating: 0, count: 16), count: 2)
    private var data: [UInt8] = [0, 0]
    private var clock: UInt8 = 0
    private var pointer = 0

    init() {
        var ignored: UInt32 = 0
        reset(interrupts: &ignored)
    }

    static func contains(_ address: UInt32) -> Bool {
        (0x0201_8000..<0x0201_A000).contains(address) && address & 0x1FF < 8
    }

    /// Hardware reset, and the clock select cleared.
    mutating func reset(interrupts: inout UInt32) {
        hardReset(interrupts: &interrupts)
        clock = 0
    }

    mutating func readByte(at address: UInt32, interrupts: inout UInt32) -> UInt8 {
        switch address & 0x1FF {
        case 0: return controlRead(1, interrupts: &interrupts)
        case 1: return controlRead(0, interrupts: &interrupts)
        case 2: return dataRead(1, interrupts: &interrupts)
        case 3: return dataRead(0, interrupts: &interrupts)
        default: return clock
        }
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws {
        switch address & 0x1FF {
        case 0: try controlWrite(1, value, interrupts: &interrupts)
        case 1: try controlWrite(0, value, interrupts: &interrupts)
        case 2: send(1, value, interrupts: &interrupts)
        case 3: send(0, value, interrupts: &interrupts)
        default: clock = value // Clock select; the setting has no modeled effect.
        }
    }

    private mutating func checkInterrupt(_ interrupts: inout UInt32) {
        if read[0][3] & 0x3F != 0 && write[0][9] & 0x08 != 0 {
            interrupts |= Self.interrupt
        } else {
            interrupts &= ~Self.interrupt
        }
    }

    // Reset images from Zilog SCC/ESCC User's Manual, §2.3.7, Table 2-7.
    // A mask selects the bits retained from the pre-reset register, not a sequence
    // of commands written to the device. WR2 and the baud-rate constants survive.
    private mutating func resetChannelState(_ channel: Int, hardware: Bool) {
        let image: [(register: Int, retained: UInt8, value: UInt8)] = [
            (0, 0, 0), (1, 0x24, 0), (3, 0xFE, 0), (4, 0xFB, 0x04),
            (5, 0x61, 0), (10, hardware ? 0 : 0x60, 0),
            (11, hardware ? 0 : 0xFF, hardware ? 0x08 : 0),
            // Keep loopback disabled on reset, matching the established NMOS model.
            // The later SCC/ESCC table instead sets WR14 bit 4 on hardware reset.
            (14, hardware ? 0xC0 : 0xC3, 0x20), (15, 0, 0xF8)
        ]
        for field in image {
            write[channel][field.register] = write[channel][field.register] & field.retained | field.value
        }
        read[channel][0] = read[channel][0] & 0xB8 | 0x44
        read[channel][1] = read[channel][1] & 0x01 | 0x06
        read[channel][10] &= 0x40
        // RR3 belongs to channel A and holds both channels' pending sources.
        read[0][3] &= channel == 0 ? 0x07 : 0x38
    }

    private mutating func channelReset(_ channel: Int, interrupts: inout UInt32) {
        resetChannelState(channel, hardware: false)
        write[0][9] &= 0xDF
        checkInterrupt(&interrupts)
    }

    private mutating func hardReset(interrupts: inout UInt32) {
        for channel in 0..<2 { resetChannelState(channel, hardware: true) }
        write[0][9] = write[0][9] & 0x03 | 0xC0
        pointer = 0
        checkInterrupt(&interrupts)
    }

    private mutating func receive(_ channel: Int, _ value: UInt8, interrupts: inout UInt32) {
        data[channel] = value
        read[channel][0] |= 0x01
        if write[channel][1] & 0x18 != 0 {
            read[0][3] |= channel == 1 ? 0x04 : 0x20
            checkInterrupt(&interrupts)
        }
    }

    private mutating func send(_ channel: Int, _ value: UInt8, interrupts: inout UInt32) {
        if write[channel][14] & 0x10 != 0 { receive(channel, value, interrupts: &interrupts) }
        if write[channel][1] & 0x02 != 0 {
            read[0][3] |= channel == 1 ? 0x02 : 0x10
            checkInterrupt(&interrupts)
        }
    }

    /// Channel A asks the DMA controller for the bytes it transmits (WR1 bits 7–5 = 110).
    var transmitRequest: Bool { write[0][1] & 0xE0 == 0xC0 }

    /// A byte the DMA controller hands to channel A's transmitter.
    mutating func transmitRequested(_ value: UInt8, interrupts: inout UInt32) {
        send(0, value, interrupts: &interrupts)
    }

    private mutating func dataRead(_ channel: Int, interrupts: inout UInt32) -> UInt8 {
        read[channel][0] &= ~0x01
        read[0][3] &= ~(channel == 1 ? 0x04 : 0x20)
        checkInterrupt(&interrupts)
        return data[channel]
    }

    private func interruptVector(_ channel: Int) -> UInt8 {
        var value = write[0][2]
        guard channel == 1 else { return value }
        let pending = read[0][3]
        // Highest pending source first: A Rx, A Tx, A status, B Rx, B Tx, B status.
        let codes: [(UInt8, UInt8, UInt8)] = [(0x20, 0x30, 0x0C), (0x10, 0x10, 0x08), (0x08, 0x50, 0x0A),
                                              (0x04, 0x20, 0x04), (0x02, 0x00, 0x00), (0x01, 0x40, 0x02)]
        let high = write[0][9] & 0x10 != 0
        if pending == 0 { return value | (high ? 0x60 : 0x06) }
        if let code = codes.first(where: { pending & $0.0 != 0 }) { value |= high ? code.1 : code.2 }
        return value
    }

    private mutating func controlRead(_ channel: Int, interrupts: inout UInt32) -> UInt8 {
        defer { pointer = 0 }
        switch pointer {
        case 0, 1, 3, 10: return read[channel][pointer]
        case 12, 13, 15: return write[channel][pointer]
        case 2: return interruptVector(channel)
        case 8: return dataRead(channel, interrupts: &interrupts)
        default: return 0 // An undefined register reads as zero.
        }
    }

    private mutating func controlWrite(_ channel: Int, _ value: UInt8, interrupts: inout UInt32) throws {
        if pointer == 0 {
            pointer = Int(value & 7) | (value & 0x38 == 0x08 ? 8 : 0)
            if value & 0x38 == 0x28 { // Reset pending Tx interrupt.
                read[0][3] &= ~(channel == 1 ? 0x02 : 0x10)
                checkInterrupt(&interrupts)
            }
            return
        }
        let register = pointer
        pointer = 0
        switch register {
        case 1:
            // W/REQ enabled: only channel A asking the DMA controller for the bytes it
            // transmits (bits 7–5 = 110) is modeled, which the 68030 ROM's SCC test uses.
            if value & 0x80 != 0 && (channel != 0 || value & 0xE0 != 0xC0) { throw Unsupported.dmaRequest }
            if value & 0x02 == 0 { read[0][3] &= ~(channel == 1 ? 0x02 : 0x10) }
            if value & 0x18 == 0 { read[0][3] &= ~(channel == 1 ? 0x04 : 0x20) }
            if value & 0x01 == 0 { read[0][3] &= ~(channel == 1 ? 0x01 : 0x08) }
            write[channel][1] = value
            checkInterrupt(&interrupts)
        case 9: // Master interrupt control: one register shared by both channels.
            write[0][9] = value
            switch value & 0xC0 {
            case 0x80: channelReset(0, interrupts: &interrupts)
            case 0x40: channelReset(1, interrupts: &interrupts)
            case 0xC0:
                hardReset(interrupts: &interrupts)
                // Z8530 Technical Manual §7.1.10: software reset takes MIE,
                // status-high and DLC from the command, unlike the reset pin.
                write[0][9] = value & 0xDF
            default: break
            }
            checkInterrupt(&interrupts)
        case 8:
            write[channel][8] = value
            send(channel, value, interrupts: &interrupts)
        default:
            write[channel][register] = value
        }
    }
}
