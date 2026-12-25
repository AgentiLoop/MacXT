// One of the two serial channels, with nothing on its line. Manual: Zilog Z8530 SCC Technical
// Manual, WR0, WR1, WR3, WR12 to WR15, RR0 and RR3. CLEANROOM_II.md, 4.1, 4.2 and 4.6.
//
// Only what a guest can see again is kept: of the registers written, WR12, WR13 and WR15 read back
// and WR1, WR3 and WR14 change what the channel does. The others are taken and forgotten.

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
        static let dma = Requests(rawValue: 0x80)

        /// The DMA channel is asked for bytes to transmit, the only request a board here serves.
        var isTransmitDMA: Bool { rawValue & 0xE0 == 0xC0 }

        /// Bits 4 and 3: when a received character interrupts.
        enum ReceiveInterrupt: UInt8 { case never, onFirstCharacter, onEveryCharacter, onSpecialConditionsOnly }
        var receiveInterrupt: ReceiveInterrupt { ReceiveInterrupt(rawValue: rawValue >> 3 & 3)! }
    }

    var requests: Requests = []
    var pending: Sources = []
    var isLoopedBack = false
    /// WR3, bit 0: with it clear nothing is received.
    var isReceiverEnabled = false
    /// WR12 and WR13, the time constant, and WR15.
    var timeConstantLow: UInt8 = 0
    var timeConstantHigh: UInt8 = 0
    var externalEnables: UInt8 = 0xF8
    /// The characters the guest has not taken yet, the oldest first. The chip has room for three.
    private var receivedCharacters: [UInt8] = []
    private static let mostReceivedCharacters = 3
    /// "On first character" interrupts once, until WR0's command asks for the next one.
    private var awaitsFirstCharacter = true

    /// RR0: the transmitter is always empty and under-run.
    var status: UInt8 { 0x44 | (receivedCharacters.isEmpty ? 0 : 1) }

    /// What either reset leaves alone: the time constant.
    mutating func reset() {
        requests = []
        pending = []
        isLoopedBack = false
        isReceiverEnabled = false
        externalEnables = 0xF8
        receivedCharacters = []
        awaitsFirstCharacter = true
    }

    mutating func interruptOnNextCharacter() { awaitsFirstCharacter = true }

    /// The byte is gone at once, and back at the receiver if the channel is looped.
    mutating func send(_ byte: UInt8) {
        if isLoopedBack { receive(byte) }
        if requests.contains(.transmitInterrupt) { pending.insert(.transmit) }
    }

    /// A character with no room is lost; the chip's report of that is not modelled.
    private mutating func receive(_ character: UInt8) {
        guard isReceiverEnabled, receivedCharacters.count < Self.mostReceivedCharacters else { return }
        receivedCharacters.append(character)
        switch requests.receiveInterrupt {
        case .onEveryCharacter: pending.insert(.receive)
        case .onFirstCharacter:
            if awaitsFirstCharacter { pending.insert(.receive) }
            awaitsFirstCharacter = false
        case .never, .onSpecialConditionsOnly: break
        }
    }

    /// The oldest character, or 0 with none there. The interrupt stands while each character asks
    /// for one and more wait.
    mutating func takeCharacter() -> UInt8 {
        guard !receivedCharacters.isEmpty else { return 0 }
        let character = receivedCharacters.removeFirst()
        if receivedCharacters.isEmpty || requests.receiveInterrupt != .onEveryCharacter { pending.remove(.receive) }
        return character
    }
}
