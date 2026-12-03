/// MC68HC68T1 RAM subset. SCR2 supplies one exchange per falling clock edge.
/// References: Motorola MC68HC68T1/D address map; Previous rtcnvram.c interface.
/// Clock/calendar, status/control and bursts crossing the RAM boundary are unsupported.
struct RTCSerial {
    // Blank volatile backing is an emulator default, not factory NeXT configuration.
    private var ram = [UInt8](repeating: 0, count: 32)
    private var command: UInt8 = 0
    private var bits = 0
    private var value: UInt8 = 0
    private var atBoundary = false

    enum Unsupported: Error, CustomStringConvertible {
        case command(UInt8), burstBoundary

        var description: String {
            switch self {
            case .command(let value): "Unimplemented RTC command: 0x" + String(value, radix: 16)
            case .burstBoundary: "Unimplemented RTC burst across RAM boundary"
            }
        }
    }

    mutating func resetInterface() {
        command = 0
        bits = 0
        value = 0
        atBoundary = false
    }

    mutating func exchange(_ input: Bool) throws -> Bool {
        if bits < 8 {
            let next = (command << 1) | (input ? 1 : 0)
            if bits == 7 && next & 0x7F >= 32 { throw Unsupported.command(next) }
            command = next
            bits += 1
            return input
        }
        guard !atBoundary else { throw Unsupported.burstBoundary }
        let address = Int(command & 0x1F)
        let writing = command & 0x80 != 0
        if bits == 8 { value = writing ? 0 : ram[address] }
        let output: Bool
        if writing {
            value = (value << 1) | (input ? 1 : 0)
            output = input
        } else {
            output = value & (0x80 >> (bits - 8)) != 0
        }
        bits += 1
        if bits == 16 {
            if writing { ram[address] = value }
            atBoundary = address == 31
            if !atBoundary { command += 1 }
            bits = 8
        }
        return output
    }
}