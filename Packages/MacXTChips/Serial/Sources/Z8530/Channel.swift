// One of the two serial channels, with nothing on its line. Manual: Zilog Z8530 SCC Technical
// Manual, WR1, WR12 to WR15, RR0 and RR3. CLEANROOM_II.md, 4.1, 4.2 and 4.6.
//
// Only what a guest can see again is kept: of the registers written, WR12, WR13 and WR15 read back
// and WR1 and WR14 change what the channel does. The others are taken and forgotten.

struct Channel {
    /// What asks for the processor, by the bits RR3 has for channel B; channel A's are three up.
    struct Sources: OptionSet {
        let rawValue: UInt8
        static let receive = Sources(rawValue: 4)
        static let transmit = Sources(rawValue: 2)
        static let external = Sources(rawValue: 1)
    }

    /// WR1.
    struct Requests: OptionSet {
        let rawValue: UInt8
        static let transmitInterrupt = Requests(rawValue: 0x02)
        /// Either bit: on the first character or on all.
        static let receiveInterrupts = Requests(rawValue: 0x18)
        static let dma = Requests(rawValue: 0x80)

        /// The DMA channel is asked for bytes to transmit, the only request a board here serves.
        var isTransmitDMA: Bool { rawValue & 0xE0 == 0xC0 }
    }

    var requests: Requests = []
    var pending: Sources = []
    var isLoopedBack = false
    /// WR12 and WR13, the time constant, and WR15.
    var timeConstantLow: UInt8 = 0
    var timeConstantHigh: UInt8 = 0
    var externalEnables: UInt8 = 0xF8
    private var received: UInt8 = 0
    private var hasCharacter = false

    /// RR0: the transmitter is always empty and under-run.
    var status: UInt8 { 0x44 | (hasCharacter ? 1 : 0) }

    /// What either reset leaves alone: the time constant and the character received.
    mutating func reset() {
        requests = []
        pending = []
        isLoopedBack = false
        externalEnables = 0xF8
        hasCharacter = false
    }

    /// The byte is gone at once, and back if the channel is looped.
    mutating func send(_ byte: UInt8) {
        if isLoopedBack {
            received = byte
            hasCharacter = true
            if !requests.isDisjoint(with: .receiveInterrupts) { pending.insert(.receive) }
        }
        if requests.contains(.transmitInterrupt) { pending.insert(.transmit) }
    }

    mutating func takeCharacter() -> UInt8 {
        hasCharacter = false
        pending.remove(.receive)
        return received
    }
}
