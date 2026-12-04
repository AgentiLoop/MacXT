// DSP56001 host interface, adapted from Previous's dsp_core.c and dsp_cpu.c.
// Original DSP emulation: (C) 2003-2008 ARAnyM developer team.
// SPDX-License-Identifier: GPL-2.0-or-later
// Reference revision and remaining integration work: DSP_EMULATION.md.

/// The CPU and DSP sides of the host port. Not connected to the machine until
/// instruction execution and DMA are implemented; this does not synthesize sound.
struct DSPHostInterface {
    private(set) var control: UInt8 = 0
    private(set) var command: UInt8 = 0x12
    private(set) var status: UInt8 = 0x06
    private(set) var vector: UInt8 = 0x0F
    private(set) var dspControl: UInt8 = 0
    private(set) var dspStatus: UInt8 = 0x02
    private var hostTransmit: UInt32 = 0
    private var hostReceive: UInt32 = 0
    private var dspTransmit: UInt32 = 0
    private var dspReceive: UInt32 = 0

    /// Internal P RAM survives reset, as in Previous. Only the host loader writes it here.
    private(set) var bootstrapProgram = [UInt32](repeating: 0, count: 512)
    private(set) var bootstrapCount = 0
    private(set) var bootstrapLoading = false
    private(set) var bootstrapComplete = false

    var hostInterrupt: Bool { status & 0x80 != 0 }
    var receiveInterrupt: Bool { dspControl & dspStatus & 1 != 0 }
    var transmitInterrupt: Bool { dspControl & dspStatus & 2 != 0 }
    var commandInterrupt: Bool { dspControl & dspStatus & 4 != 0 }
    /// Zero for programmed I/O, otherwise bytes per packed DMA word (3, 2, or 1).
    var dmaWordBytes: Int { control & 0x60 == 0 ? 0 : 4 - Int((control >> 5) & 3) }
    /// ICR RREQ/TREQ bits. The board DMA adapter must interpret these, not transfer here.
    var dmaDirection: UInt8 { control & 3 }

    mutating func reset() {
        let program = bootstrapProgram
        self = DSPHostInterface()
        bootstrapProgram = program
    }

    /// Mode-1 host bootstrap, equivalent to Previous's accelerated ROM loader.
    /// Completion tells a future core to start at P:0 with R0=count and OMR=2.
    mutating func beginHostBootstrap() {
        reset()
        bootstrapLoading = true
    }

    mutating func readHost(_ register: UInt32) -> UInt8 {
        switch register & 7 {
        case 0: return control
        case 1: return command
        case 2: return status
        case 3: return vector
        case 4: return 0
        case 5: return UInt8(truncatingIfNeeded: hostReceive >> 16)
        case 6: return UInt8(truncatingIfNeeded: hostReceive >> 8)
        default:
            let low = UInt8(truncatingIfNeeded: hostReceive)
            status &= ~1
            transferToHost()
            updateStatus()
            return low
        }
    }

    mutating func writeHost(_ value: UInt8, register: UInt32) {
        switch register & 7 {
        case 0:
            control = value & 0x7B // reserved bit 2, self-clearing INIT
            dspStatus = (dspStatus & ~0x18) | (control & 0x18)
            status = (status & ~0x40) | (dmaWordBytes == 0 ? 0 : 0x40)
            if value & 0x80 != 0 {
                if value & 1 != 0 { status &= ~1; dspStatus |= 2 }
                if value & 2 != 0 { status |= 2; dspStatus &= ~1 }
            }
            if bootstrapLoading && control & 8 != 0 { finishBootstrap() }
        case 1:
            command = value & 0x9F
            dspStatus = (dspStatus & ~4) | (command & 0x80 == 0 ? 0 : 4)
        case 2, 4: break // read-only
        case 3: vector = value
        case 5: hostTransmit = (hostTransmit & 0x00FFFF) | UInt32(value) << 16
        case 6: hostTransmit = (hostTransmit & 0xFF00FF) | UInt32(value) << 8
        default:
            hostTransmit = (hostTransmit & 0xFFFF00) | UInt32(value)
            if bootstrapLoading {
                bootstrapProgram[bootstrapCount] = hostTransmit
                bootstrapCount += 1
                if bootstrapCount == bootstrapProgram.count { finishBootstrap() }
            } else {
                status &= ~2
                transferToDSP()
            }
        }
        updateStatus()
    }

    mutating func writeDSPControl(_ value: UInt32) {
        dspControl = UInt8(value & 0x1F)
        status = (status & ~0x18) | (dspControl & 0x18)
    }

    /// HRX read consumes one word and refills from the host holding register, if full.
    mutating func readDSPData() -> UInt32 {
        let word = dspReceive
        dspStatus &= ~1
        transferToDSP()
        updateStatus()
        return word
    }

    /// HTX write; software must observe HTDE before writing another word.
    mutating func writeDSPData(_ value: UInt32) {
        dspTransmit = value & 0xFF_FFFF
        dspStatus &= ~2
        transferToHost()
        updateStatus()
    }

    /// Called when the core accepts a host-command interrupt, not merely when pending.
    mutating func acknowledgeCommand() -> UInt16? {
        guard dspStatus & 4 != 0 else { return nil }
        command &= ~0x80
        dspStatus &= ~4
        return UInt16(command & 0x1F) * 2
    }

    private mutating func finishBootstrap() {
        bootstrapLoading = false
        bootstrapComplete = true
    }

    private mutating func transferToDSP() {
        guard status & 2 == 0, dspStatus & 1 == 0 else { return }
        dspReceive = hostTransmit
        dspStatus |= 1
        status |= 2
    }

    private mutating func transferToHost() {
        guard status & 1 == 0, dspStatus & 2 == 0 else { return }
        hostReceive = dspTransmit
        dspStatus |= 2
        status |= 1
    }

    private mutating func updateStatus() {
        // TRDY requires both the holding register and DSP receive register to be empty.
        status = (status & ~4) | (status & 2 != 0 && dspStatus & 1 == 0 ? 4 : 0)
        status = (status & ~0x80) | (control & status & 3 != 0 ? 0x80 : 0)
    }
}
