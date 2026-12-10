/// What an Ethernet controller is plugged into. The controller calls both from the
/// emulation thread.
protocol NetworkAttachment: AnyObject, Sendable {
    /// A frame the machine has sent, without its checksum.
    func transmit(_ frame: [UInt8])
    /// The next frame for the machine, if one is waiting.
    func receive() -> [UInt8]?
}

/// Non-Turbo MB8795 Ethernet controller registers at $02006000–$0200600F, the block
/// repeating every $20 bytes through $02006FFF. NetBSD's next68k/include/cpu.h documents
/// the controller at $02006000 (NEXT_P_ENET) and its two DMA CSRs at $02000110 and
/// $02000150; Fujitsu's MB8795 data sheet is not held by this project, so the registers
/// modelled are those NeXTSTEP's driver and the ROM drive.
/// Out of reset, `io` moves frames by DMA: with loopback
/// enabled a transmitted frame is received again; with a `network` attached and selected,
/// frames go to it and come from it; otherwise the transmission fails with 16 collisions.
struct Ethernet {
    /// Where a transmitted frame goes. A thin-wire transceiver hears its own frames, a
    /// twisted-pair one does not.
    enum Link { case disconnected, loopback, thinWire, twistedPair }

    /// The network on the board's connector: twisted pair on the 68040 boards, thin wire
    /// on the 68030 board, which has no other.
    var network: (any NetworkAttachment)?

    // Interrupt status bits, named in NetBSD's next68k/include/cpu.h.
    static let receiveInterrupt: UInt32 = 0x0000_0200
    static let transmitInterrupt: UInt32 = 0x0000_0400

    /// Offset 0–$F for addresses that decode to the Ethernet block. Offsets $10–$14 are
    /// the memory-timing latches, modeled in BoardRegisters.
    /// A turbo board decodes with mask $1F00F: the block repeats every $10 bytes.
    static func register(_ address: UInt32, turbo: Bool = false) -> UInt32? {
        guard (0x0200_6000..<0x0200_7000).contains(address) else { return nil }
        if turbo { return address & 0x0F }
        return address & 0x1F < 0x10 ? address & 0x1F : nil
    }

    /// The turbo boards' controller, which has its own register layout:
    /// transmitter and receiver are enabled by bit $80 of their mode registers, bit $02 of
    /// the transmit mode is loopback and bit $04 selects twisted pair; the status and
    /// mask bits differ; register 6 reads the reset bit and "bad twisted pair" ($40),
    /// register 7 the last received frame's length modulo 16. With neither loopback nor
    /// twisted pair selected and no thin-wire network attached, reading the receive
    /// status is a bus error.
    var turbo = false

    /// The link's speed in megabits a second: 10, 100, 1000 or 2500. The controller has
    /// no register for it and the guest's driver nothing to set: it is how closely frames
    /// follow one another. At 10 a pass of `io` comes every 500 µs (40 while a frame is
    /// being received) and moves one frame each way. Above 10 a pass follows `pace`
    /// microseconds (50, 5 and 2) after a frame has moved and after the guest has written
    /// a mode register or the control register of one of the DMA channels; with nothing
    /// moving the passes thin out to every 500 µs again.
    ///
    /// Above 10 a frame is also not taken from the network before the guest has made the
    /// receive channel ready for it and for the frame after it (`ethernetReceiveArmed`), for up
    /// to the 500 µs that a pass at 10 lasts: it waits where it is, as in a switch.
    /// NeXTSTEP's driver gives the channel one buffer ahead after each frame, and when
    /// frames come faster than it does that the channel runs out of buffers and the
    /// driver does not start it again.
    var megabitsPerSecond = 10
    static let speeds = [10, 100, 1000, 2500]
    /// Microseconds from one pass to the next while frames move.
    var pace: Int { max(1, 5000 / megabitsPerSecond) }
    /// The guest has written a mode register: something may be ready to move.
    var modeWritten = false
    // Above 10 Mb: microseconds to the next pass when nothing moves, and since when
    // the network's next frame has been waiting for the receive channel.
    private var lull = 500
    private var heldSince: UInt64?

    private var transmitStatus: UInt8 = 0
    private var transmitMask: UInt8 = 0
    private var transmitMode: UInt8 = 0
    private var receiveStatus: UInt8 = 0
    private var receiveMask: UInt8 = 0
    private var receiveMode: UInt8 = 0
    private var nodeID = [UInt8](repeating: 0, count: 6)
    // Offsets 6 and $E read back the last byte written to them; the TDR
    // counter at 7 and $F always reads 0.
    private var latched: [UInt8] = [0, 0]
    private var inReset = true
    private var transmitBuffer: [UInt8] = []
    private var receivePacket: [UInt8] = []
    private var receivePosition = 0
    private var receiving = false
    private var receiveChain = false

    init() {
        var ignored: UInt32 = 0
        reset(interrupts: &ignored)
    }

    /// Held in reset, with the transmitter ready.
    /// Masks, modes and the node ID keep their values.
    mutating func reset(interrupts: inout UInt32) {
        inReset = true
        transmitBuffer = []
        receivePacket = []
        receivePosition = 0
        receiving = false
        heldSince = nil
        transmitStatus = turbo ? 0 : 0x80
        checkInterrupts(&interrupts)
    }

    /// `savedNibble` is the DMA controller's count for register 7 of a turbo board.
    func readByte(at address: UInt32, savedNibble: UInt8 = 0) throws -> UInt8 {
        guard let register = Self.register(address, turbo: turbo) else { throw NeXTBusError(address: address, write: false) }
        if turbo {
            switch register {
            case 0x2:
                if transmitMode & 0x06 == 0 { throw NeXTBusError(address: address, write: false) }
            // Bit $40: twisted pair selected with nothing on it.
            case 0x6: return (inReset ? 0x80 : 0) | (transmitMode & 0x04 != 0 && network == nil ? 0x40 : 0)
            case 0x7: return savedNibble & 0x0F
            case 0xE, 0xF: return 0
            default: break
            }
        }
        switch register {
        case 0x0: return transmitStatus
        case 0x1: return transmitMask
        case 0x2: return receiveStatus
        case 0x3: return receiveMask
        case 0x4: return transmitMode
        case 0x5: return receiveMode
        case 0x6: return latched[0]
        case 0x8...0xD: return nodeID[Int(address & 0x1F) - 8]
        case 0xE: return latched[1]
        default: return 0 // TDR bit counter, not modeled
        }
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) {
        guard let register = Self.register(address, turbo: turbo) else { return }
        switch register {
        case 0x0: transmitStatus &= ~(value & (turbo ? 0xBE : 0x0F))
        case 0x1: transmitMask = value & (turbo ? 0xBE : 0xAF)
        case 0x2: receiveStatus &= ~(value & (turbo ? 0xDF : 0x8F))
        case 0x3: receiveMask = value & (turbo ? 0xDF : 0x9F)
        case 0x4: transmitMode = value; modeWritten = true
        case 0x5: receiveMode = value; modeWritten = true
        case 0x6:
            latched[0] = value
            // Entering reset makes the transmitter ready; leaving it starts io.
            inReset = value & 0x80 != 0
            if inReset { transmitStatus = turbo ? 0 : 0x80 }
        case 0x8...0xD: nodeID[Int(address & 0x1F) - 8] = value
        case 0xE: latched[1] = value
        default: break
        }
        checkInterrupts(&interrupts)
    }

    /// The link as the registers select it. Non-turbo boards loop back
    /// unless bit $02 of the transmit mode is set; the 68040 ones choose the twisted-pair
    /// transceiver through the board (`twistedPair`), and with it there is no loopback.
    /// Turbo boards loop back when bit $02 is set and choose twisted pair with bit $04.
    func link(twistedPair: Bool, thinWireOnly: Bool) -> Link {
        if turbo {
            if transmitMode & 0x02 != 0 { return .loopback }
            return transmitMode & 0x04 != 0 && network != nil ? .twistedPair : .disconnected
        }
        if twistedPair && !thinWireOnly { return network != nil ? .twistedPair : .disconnected }
        if transmitMode & 0x02 == 0 { return .loopback }
        return thinWireOnly && network != nil ? .thinWire : .disconnected
    }

    /// One Ethernet_IO_Handler pass of frame I/O over `link`. Returns microseconds until
    /// the next pass (at 10 Mb 500, or 40 while receiving; see `megabitsPerSecond`), or
    /// nil while the controller is held in reset.
    mutating func io(link: Link, now: UInt64, dma: inout DMAController, ram: inout [UInt8],
                     interrupts: inout UInt32) throws -> Int? {
        guard !inReset else { return nil }
        let loopback = link == .loopback
        // A frame or part of one went in or out in this pass.
        var moved = false
        // The next frame from the network, once the last has been dealt with.
        if receivePacket.isEmpty, link == .thinWire || link == .twistedPair {
            if megabitsPerSecond > 10 && !dma.ethernetReceiveArmed && now &- (heldSince ?? now) < 500 {
                heldSince = heldSince ?? now
            } else {
                heldSince = nil
            }
            while heldSince == nil, receivePacket.isEmpty, let frame = network?.receive() {
                receive(frame)
                moved = true
            }
        }
        if receivePosition < receivePacket.count {
            if !receiving {
                receiveChain = false
                if receivePacket.count < 64 && receiveMode & 0x08 == 0 {
                    receiveStatus |= 0x08 // short packet
                    dropReceivedPacket()
                } else {
                    receiving = true
                }
            }
            if receiving {
                let before = receivePosition
                try dma.ethernetReceive(receivePacket, position: &receivePosition, endOfChain: receiveChain,
                                        ram: &ram, interrupts: &interrupts)
                if receivePosition == before {
                    receiveStatus |= 0x01 // overflow
                    if turbo { receiveMode &= ~0x80 } // the receiver switches itself off
                    receiveChain = false
                    dropReceivedPacket()
                } else if receivePosition < receivePacket.count {
                    receiveChain = true
                    moved = true
                } else {
                    receiveChain = false
                    receiveStatus |= 0x80 // packet OK
                    if loopback { transmitStatus |= 0x20 } // transmitted packet received
                    dropReceivedPacket()
                    moved = true
                }
            }
        }
        if turbo {
            // Each DMA buffer goes out as it is and the transmitter is ready again.
            if transmitMode & 0x80 != 0 && transmitStatus & 0x40 == 0 {
                _ = dma.ethernetTransmit(into: &transmitBuffer, ram: ram, interrupts: &interrupts)
                if !transmitBuffer.isEmpty {
                    if link == .disconnected { transmitStatus |= 0x02 } else { send(transmitBuffer, link: link) } // 16 collisions
                    transmitBuffer = []
                    transmitStatus |= 0x80
                    moved = true
                }
            }
        } else if transmitStatus & 0x80 != 0 && transmitStatus & 0x40 == 0 {
            let before = transmitBuffer.count
            var done = dma.ethernetTransmit(into: &transmitBuffer, ram: ram, interrupts: &interrupts) ?? false
            if transmitBuffer.count != before { moved = true }
            if !transmitBuffer.isEmpty {
                transmitStatus &= ~0x30
                if transmitBuffer.count == before && !done {
                    transmitStatus |= 0x08 // underflow
                    transmitBuffer = []
                } else if link == .disconnected {
                    transmitStatus |= 0x02 // 16 collisions: nothing on the wire
                    transmitBuffer = []
                    done = false
                } else if transmitBuffer.count > 15 {
                    // The last 15 bytes of each DMA buffer are dropped;
                    // a frame of 15 bytes or fewer is an early-EOP error below.
                    transmitBuffer.removeLast(15)
                } else if done {
                    transmitBuffer = []
                    done = false
                }
            }
            if done {
                send(transmitBuffer, link: link)
                transmitBuffer = []
            }
        }
        checkInterrupts(&interrupts)
        guard megabitsPerSecond > 10 else { return receiving ? 40 : 500 }
        if receiving { return max(1, 400 / megabitsPerSecond) }
        lull = moved ? pace : min(500, lull * 2)
        // A frame that is held back is taken when the guest writes a control register,
        // which brings a pass, or when its time is up.
        if let heldSince { return max(lull, 500 - Int(now - heldSince)) }
        return lull
    }

    private mutating func send(_ frame: [UInt8], link: Link) {
        if link == .thinWire || link == .twistedPair { network?.transmit(frame) }
        if link == .loopback || link == .thinWire { receive(frame) }
    }

    private mutating func dropReceivedPacket() {
        receivePacket = []
        receivePosition = 0
        receiving = false
        transmitStatus &= ~0x40 // net busy
    }

    /// The non-Turbo address filter, then the frame waits for the receiver.
    private mutating func receive(_ frame: [UInt8]) {
        guard frame.count >= 6 else { return }
        let broadcast = frame[0..<6].allSatisfy { $0 == 0xFF }
        let me = frame[0..<5].elementsEqual(nodeID[0..<5]) && (frame[5] == nodeID[5] || receiveMode & 0x10 != 0)
        let accepted: Bool
        if turbo {
            // Enabled ($80), any ($01), own ($02), else broadcast only.
            let own = frame[0..<6].elementsEqual(nodeID)
            accepted = receiveMode & 0x80 != 0 && (receiveMode & 0x01 != 0 || broadcast || (receiveMode & 0x02 != 0 && own))
        } else {
        switch receiveMode & 3 {
        case 1: accepted = broadcast || me || (frame[0] & 1 != 0 && frame[0] & 0xFE == nodeID[0]
                                               && frame[1] == nodeID[1] && frame[2] == nodeID[2])
        case 2: accepted = broadcast || me || frame[0] & 1 != 0
        case 3: accepted = true
        default: accepted = false
        }
        }
        guard accepted else { return }
        // Four CRC bytes; shorter frames are padded to the 64-byte minimum.
        receivePacket = frame + [UInt8](repeating: 0, count: max(4, 64 - frame.count))
        receivePosition = 0
        transmitStatus |= 0x40
    }

    private func checkInterrupts(_ interrupts: inout UInt32) {
        if transmitStatus & transmitMask != 0 { interrupts |= Self.transmitInterrupt } else { interrupts &= ~Self.transmitInterrupt }
        if receiveStatus & receiveMask != 0 { interrupts |= Self.receiveInterrupt } else { interrupts &= ~Self.receiveInterrupt }
    }
}
