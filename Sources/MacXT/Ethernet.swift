/// Non-Turbo MB8795 Ethernet controller registers at $02006000–$0200600F, with no network
/// attached. Reference: Previous src/ethernet.c 30–296 and 747–800, ioMemTabNEXT.c
/// 154–169 (itomato mirror, decode mask $1F01F, so the block repeats every $20 bytes
/// through $02006FFF); emulator evidence, not NeXT hardware documentation.
/// No network is attached. Out of reset, `io` (enet_io, ethernet.c 476–586) moves frames
/// by DMA: with loopback enabled a transmitted frame is received again, otherwise the
/// transmission fails with 16 collisions.
struct Ethernet {
    // Interrupt status bits, Previous src/sysReg.h 33–34.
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

    /// The turbo boards' controller (Previous ethernet.c 577–730, ioMemTabTurbo.c 78–93):
    /// transmitter and receiver are enabled by bit $80 of their mode registers, bit $02 of
    /// the transmit mode is loopback and bit $04 selects twisted pair; the status and
    /// mask bits differ; register 6 reads the reset bit and "bad twisted pair" ($40),
    /// register 7 the last received frame's length modulo 16. With neither loopback nor
    /// twisted pair selected and no thin-wire network attached, reading the receive
    /// status is a bus error.
    var turbo = false

    private var transmitStatus: UInt8 = 0
    private var transmitMask: UInt8 = 0
    private var transmitMode: UInt8 = 0
    private var receiveStatus: UInt8 = 0
    private var receiveMask: UInt8 = 0
    private var receiveMode: UInt8 = 0
    private var nodeID = [UInt8](repeating: 0, count: 6)
    // Offsets 6 and $E read back the last byte written to Previous's I/O memory; the TDR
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

    /// Ethernet_Reset(true): the controller is held in reset with the transmitter ready.
    /// Masks, modes and the node ID keep their values.
    mutating func reset(interrupts: inout UInt32) {
        inReset = true
        transmitBuffer = []
        receivePacket = []
        receivePosition = 0
        receiving = false
        transmitStatus = turbo ? 0 : 0x80
        checkInterrupts(&interrupts)
    }

    /// `savedNibble` is the DMA controller's count for register 7 of a turbo board.
    func readByte(at address: UInt32, savedNibble: UInt8 = 0) throws -> UInt8 {
        let register = Self.register(address, turbo: turbo)!
        if turbo {
            switch register {
            case 0x2:
                if transmitMode & 0x06 == 0 { throw NeXTBusError(address: address, write: false) }
            case 0x6: return (inReset ? 0x80 : 0) | (transmitMode & 0x04 != 0 ? 0x40 : 0)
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
        default: return 0 // TDR bit counter, not modeled by Previous either
        }
    }

    mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) {
        switch Self.register(address, turbo: turbo)! {
        case 0x0: transmitStatus &= ~(value & (turbo ? 0xBE : 0x0F))
        case 0x1: transmitMask = value & (turbo ? 0xBE : 0xAF)
        case 0x2: receiveStatus &= ~(value & (turbo ? 0xDF : 0x8F))
        case 0x3: receiveMask = value & (turbo ? 0xDF : 0x9F)
        case 0x4: transmitMode = value
        case 0x5: receiveMode = value
        case 0x6:
            latched[0] = value
            // enet_reset: entering reset makes the transmitter ready; leaving it starts io.
            inReset = value & 0x80 != 0
            if inReset { transmitStatus = turbo ? 0 : 0x80 }
        case 0x8...0xD: nodeID[Int(address & 0x1F) - 8] = value
        case 0xE: latched[1] = value
        default: break
        }
        checkInterrupts(&interrupts)
    }

    /// One Ethernet_IO_Handler pass. `loopback` is enet_state()'s EN_LOOPBACK; any other
    /// state is disconnected here. Returns microseconds until the next pass (500, or 40
    /// while receiving), or nil while the controller is held in reset.
    mutating func io(loopback bmapLoopback: Bool, dma: inout DMAController, ram: inout [UInt8],
                     interrupts: inout UInt32) throws -> Int? {
        guard !inReset else { return nil }
        // Non-turbo: loopback unless TXMODE_DIS_LOOP. Turbo: loopback when TXMODE_LOOP.
        let loopback = turbo ? transmitMode & 0x02 != 0 : bmapLoopback && transmitMode & 0x02 == 0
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
                } else {
                    receiveChain = false
                    receiveStatus |= 0x80 // packet OK
                    if loopback { transmitStatus |= 0x20 } // transmitted packet received
                    dropReceivedPacket()
                }
            }
        }
        if turbo {
            // new_enet_io: each DMA buffer goes out as it is and the transmitter is ready again.
            if transmitMode & 0x80 != 0 && transmitStatus & 0x40 == 0 {
                _ = dma.ethernetTransmit(into: &transmitBuffer, ram: ram, interrupts: &interrupts)
                if !transmitBuffer.isEmpty {
                    if loopback { receive(transmitBuffer) } else { transmitStatus |= 0x02 } // 16 collisions
                    transmitBuffer = []
                    transmitStatus |= 0x80
                }
            }
        } else if transmitStatus & 0x80 != 0 && transmitStatus & 0x40 == 0 {
            let before = transmitBuffer.count
            var done = dma.ethernetTransmit(into: &transmitBuffer, ram: ram, interrupts: &interrupts) ?? false
            if !transmitBuffer.isEmpty {
                transmitStatus &= ~0x30
                if transmitBuffer.count == before && !done {
                    transmitStatus |= 0x08 // underflow
                    transmitBuffer = []
                } else if !loopback {
                    transmitStatus |= 0x02 // 16 collisions: nothing on the wire
                    transmitBuffer = []
                    done = false
                } else if transmitBuffer.count > 15 {
                    // Previous drops the last 15 bytes of each DMA buffer (enet_io 560–561);
                    // a frame of 15 bytes or fewer is an early-EOP error below.
                    transmitBuffer.removeLast(15)
                } else if done {
                    transmitBuffer = []
                    done = false
                }
            }
            if done {
                receive(transmitBuffer)
                transmitBuffer = []
            }
        }
        checkInterrupts(&interrupts)
        return receiving ? 40 : 500
    }

    private mutating func dropReceivedPacket() {
        receivePacket = []
        receivePosition = 0
        receiving = false
        transmitStatus &= ~0x40 // net busy
    }

    /// enet_receive (non-Turbo address filter), then the frame waits for the receiver.
    private mutating func receive(_ frame: [UInt8]) {
        guard frame.count >= 6 else { return }
        let broadcast = frame[0..<6].allSatisfy { $0 == 0xFF }
        let me = frame[0..<5].elementsEqual(nodeID[0..<5]) && (frame[5] == nodeID[5] || receiveMode & 0x10 != 0)
        let accepted: Bool
        if turbo {
            // enet_packet_for_me: enabled ($80), any ($01), own ($02), else broadcast only.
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
