// The Zilog Z8530 serial controller of a NeXT board, with nothing on its two lines.
//
// This file is the chip as the board reaches it: the register pointer, the registers behind it and
// the interrupt vector. Channel.swift is one of its two channels.
//
// Manual: Zilog Z8530 SCC Serial Communications Controller Technical Manual: read registers RR0,
//   RR1, RR2, RR3, RR8, RR10, RR12, RR13 and RR15; write registers WR0-WR15 with the WR9 channel
//   and hardware resets.
// What the module does, with what the manual does not give marked [compat], is specified in
//   this module's CLEANROOM_II.md.

public struct SCC {
    public enum Unsupported: Error, CustomStringConvertible {
        case dmaRequest
        public var description: String { "Unimplemented SCC DMA request mode (WR1 bit 7)" }
    }

    /// WR9, which the two channels share.
    private struct Master: OptionSet {
        let rawValue: UInt8
        static let interruptsEnabled = Master(rawValue: 0x08)
        static let statusHigh = Master(rawValue: 0x10)
        static let resetA = Master(rawValue: 0x80), resetB = Master(rawValue: 0x40)
    }

    private var a = Channel(), b = Channel()
    /// The register the next access of a control port is for.
    private var pointer = 0
    private var master: Master = []
    private var vector: UInt8 = 0

    public init() {}

    /// The hardware reset. The vector is kept.
    public mutating func reset() {
        a.reset()
        b.reset()
        master = []
        pointer = 0
    }

    /// Channel 0 is A, any other B.
    private subscript(channel: Int) -> Channel {
        get { channel == 0 ? a : b }
        _modify { if channel == 0 { yield &a } else { yield &b } }
    }

    // MARK: Interrupts and DMA

    public var interruptRequest: Bool {
        master.contains(.interruptsEnabled) && !a.pending.union(b.pending).isEmpty
    }

    /// The highest source that asks, as the three bits the vector has for it; 3 for none.
    private var highestSource: UInt8 {
        for (sources, first) in [(a.pending, UInt8(4)), (b.pending, 0)] {
            if sources.contains(.receive) { return first + 2 }
            if sources.contains(.transmit) { return first }
            if sources.contains(.external) { return first + 1 }
        }
        return 3
    }

    /// RR2 of channel B. The three bits stand in bits 3 to 1, or, with status high, in bits 4 to 6
    /// the other way round.
    private var modifiedVector: UInt8 {
        let source = highestSource
        guard master.contains(.statusHigh) else { return vector | source << 1 }
        return vector | (source & 4) << 2 | (source & 2) << 4 | (source & 1) << 6
    }

    public var transmitRequest: Bool { a.requests.isTransmitDMA }
    public mutating func transmitRequested(_ value: UInt8) { a.send(value) }

    // MARK: The data ports

    public mutating func send(_ channel: Int, _ value: UInt8) { self[channel].send(value) }
    public mutating func dataRead(_ channel: Int) -> UInt8 { self[channel].takeCharacter() }

    // MARK: The control ports

    public mutating func controlRead(_ channel: Int) -> UInt8 {
        defer { pointer = 0 }
        switch pointer {
        case 0: return self[channel].status
        case 1: return 0x06                                 // no errors, and the residue code of eight bits
        case 2: return channel == 0 ? vector : modifiedVector
        case 3: return channel == 0 ? a.pending.rawValue << 3 | b.pending.rawValue : 0
        case 8: return dataRead(channel)
        case 12: return self[channel].timeConstantLow
        case 13: return self[channel].timeConstantHigh
        case 15: return self[channel].externalEnables
        default: return 0
        }
    }

    public mutating func controlWrite(_ channel: Int, _ value: UInt8) throws {
        let register = pointer
        pointer = 0
        switch register {
        case 0:
            // Bits 2 to 0 name a register, and bits 5 to 3 are a command.
            let command = value & 0x38
            pointer = Int(value & 7) + (command == 0x08 ? 8 : 0)
            switch command {
            case 0x10: self[channel].pending.remove(.external)      // reset external/status interrupts
            case 0x20: self[channel].interruptOnNextCharacter()     // enable interrupt on next Rx character
            case 0x28: self[channel].pending.remove(.transmit)      // reset Tx interrupt pending
            default: break
            }
        case 1:
            let requests = Channel.Requests(rawValue: value)
            if requests.contains(.dma), channel != 0 || !requests.isTransmitDMA { throw Unsupported.dmaRequest }
            self[channel].requests = requests
        // One register for the chip, written through either channel (the manual's list of write
        // registers; MacXT2).
        case 2: vector = value
        case 3: self[channel].isReceiverEnabled = value & 1 != 0
        case 8: send(channel, value)
        case 9:
            // Both resets together are the hardware's.
            let written = Master(rawValue: value)
            if written.contains(.resetA) { a.reset() }
            if written.contains(.resetB) { b.reset() }
            master = written
        case 12: self[channel].timeConstantLow = value
        case 13: self[channel].timeConstantHigh = value
        case 14: self[channel].isLoopedBack = value & 0x10 != 0
        case 15: self[channel].externalEnables = value
        default: break
        }
    }
}
