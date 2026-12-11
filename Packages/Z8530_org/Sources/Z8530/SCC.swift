// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
/// Z8530 register subset. Channel 0 is A, channel 1 is B.
/// Transmit completes immediately; only local loopback and channel A transmit DMA requests are modeled.
public struct SCC {
    public enum Unsupported: Error, CustomStringConvertible {
        case dmaRequest
        public var description: String { "Unimplemented SCC DMA request mode (WR1 bit 7)" }
    }

    private var read = [[UInt8]](repeating: [UInt8](repeating: 0, count: 16), count: 2)
    private var write = [[UInt8]](repeating: [UInt8](repeating: 0, count: 16), count: 2)
    private var data: [UInt8] = [0, 0]
    private var pointer = 0

    public init() { hardReset() }

    public mutating func reset() { hardReset() }

    public var interruptRequest: Bool { read[0][3] & 0x3F != 0 && write[0][9] & 0x08 != 0 }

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

    private mutating func channelReset(_ channel: Int) {
        resetChannelState(channel, hardware: false)
        write[0][9] &= 0xDF
    }

    private mutating func hardReset() {
        for channel in 0..<2 { resetChannelState(channel, hardware: true) }
        write[0][9] = write[0][9] & 0x03 | 0xC0
        pointer = 0
    }

    private mutating func receive(_ channel: Int, _ value: UInt8) {
        data[channel] = value
        read[channel][0] |= 0x01
        if write[channel][1] & 0x18 != 0 {
            read[0][3] |= channel == 1 ? 0x04 : 0x20
        }
    }

    public mutating func send(_ channel: Int, _ value: UInt8) {
        if write[channel][14] & 0x10 != 0 { receive(channel, value) }
        if write[channel][1] & 0x02 != 0 {
            read[0][3] |= channel == 1 ? 0x02 : 0x10
        }
    }

    /// Channel A asks the DMA controller for the bytes it transmits (WR1 bits 7–5 = 110).
    public var transmitRequest: Bool { write[0][1] & 0xE0 == 0xC0 }

    /// A byte the DMA controller hands to channel A's transmitter.
    public mutating func transmitRequested(_ value: UInt8) {
        send(0, value)
    }

    public mutating func dataRead(_ channel: Int) -> UInt8 {
        read[channel][0] &= ~0x01
        read[0][3] &= ~(channel == 1 ? 0x04 : 0x20)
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

    public mutating func controlRead(_ channel: Int) -> UInt8 {
        defer { pointer = 0 }
        switch pointer {
        case 0, 1, 3, 10: return read[channel][pointer]
        case 12, 13, 15: return write[channel][pointer]
        case 2: return interruptVector(channel)
        case 8: return dataRead(channel)
        default: return 0 // An undefined register reads as zero.
        }
    }

    public mutating func controlWrite(_ channel: Int, _ value: UInt8) throws {
        if pointer == 0 {
            pointer = Int(value & 7) | (value & 0x38 == 0x08 ? 8 : 0)
            if value & 0x38 == 0x28 { // Reset pending Tx interrupt.
                read[0][3] &= ~(channel == 1 ? 0x02 : 0x10)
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
        case 9: // Master interrupt control: one register shared by both channels.
            write[0][9] = value
            switch value & 0xC0 {
            case 0x80: channelReset(0)
            case 0x40: channelReset(1)
            case 0xC0:
                hardReset()
                // Z8530 Technical Manual §7.1.10: software reset takes MIE,
                // status-high and DLC from the command, unlike the reset pin.
                write[0][9] = value & 0xDF
            default: break
            }
        case 8:
            write[channel][8] = value
            send(channel, value)
        default:
            write[channel][register] = value
        }
    }
}
