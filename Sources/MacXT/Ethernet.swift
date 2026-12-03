/// Non-Turbo MB8795 Ethernet controller registers at $02006000–$0200600F, with no network
/// attached. Reference: Previous src/ethernet.c 30–296 and 747–800, ioMemTabNEXT.c
/// 154–169 (itomato mirror, decode mask $1F01F, so the block repeats every $20 bytes
/// through $02006FFF); emulator evidence, not NeXT hardware documentation. No packet is
/// ever sent or received, and the transmitter stays ready.
struct Ethernet {
    // Interrupt status bits, Previous src/sysReg.h 33–34.
    static let receiveInterrupt: UInt32 = 0x0000_0200
    static let transmitInterrupt: UInt32 = 0x0000_0400

    /// Offset 0–$F for addresses that decode to the Ethernet block. Offsets $10–$14 are
    /// the memory-timing latches, modeled in BoardRegisters.
    static func register(_ address: UInt32) -> UInt32? {
        guard (0x0200_6000..<0x0200_7000).contains(address), address & 0x1F < 0x10 else { return nil }
        return address & 0x1F
    }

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

    init() {
        var ignored: UInt32 = 0
        reset(interrupts: &ignored)
    }

    /// Ethernet_Reset(true): the controller is held in reset with the transmitter ready.
    /// Masks, modes and the node ID keep their values.
    mutating func reset(interrupts: inout UInt32) {
        transmitStatus = 0x80
        checkInterrupts(&interrupts)
    }

    func readByte(at address: UInt32) -> UInt8 {
        switch Self.register(address)! {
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
        switch Self.register(address)! {
        case 0x0: transmitStatus &= ~(value & 0x0F)
        case 0x1: transmitMask = value & 0xAF
        case 0x2: receiveStatus &= ~(value & 0x8F)
        case 0x3: receiveMask = value & 0x9F
        case 0x4: transmitMode = value
        case 0x5: receiveMode = value
        case 0x6:
            latched[0] = value
            // enet_reset: entering reset makes the transmitter ready; leaving it would
            // start the transceiver, which has no network here.
            if value & 0x80 != 0 { transmitStatus = 0x80 }
        case 0x8...0xD: nodeID[Int(address & 0x1F) - 8] = value
        case 0xE: latched[1] = value
        default: break
        }
        checkInterrupts(&interrupts)
    }

    private func checkInterrupts(_ interrupts: inout UInt32) {
        if transmitStatus & transmitMask != 0 { interrupts |= Self.transmitInterrupt } else { interrupts &= ~Self.transmitInterrupt }
        if receiveStatus & receiveMask != 0 { interrupts |= Self.receiveInterrupt } else { interrupts &= ~Self.receiveInterrupt }
    }
}
