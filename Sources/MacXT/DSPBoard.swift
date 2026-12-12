// Clean-room board side of the DSP56001: host port, SCR2 DSP bits, memory switch, DMA bytes
// and CPU interrupt routing, written from CLEANROOM_SPEC.md (3.7) only.

import DSP
import EmulatorAudio
import NeXTDMA

/// The CPU board's half of the DSP56001 link: the host port window, the DSP bits of SCR2,
/// the external memory switch, byte-wise DMA between RAM and the host port, and the two
/// CPU interrupt lines the DSP can drive.
struct DSPBoard {
    private(set) var dsp: DSP
    var atcFrameCounts = ATCFrameCounts()

    private let generation: Generation
    private let turbo: Bool
    /// SCR2 byte 0 as the guest last wrote it.
    private var control = ControlBits(rawValue: 0)

    /// 68040 boards switch DSP memory through SCR2; the 68030 board ties it to run/reset.
    private enum Generation {
        case m68030, m68040

        var externalWords: Int { self == .m68040 ? 32 * 1024 : 8 * 1024 }
    }

    private struct ControlBits: OptionSet {
        let rawValue: UInt8
        static let running = ControlBits(rawValue: 0x80)
        static let irqBAtBlockEnd = ControlBits(rawValue: 0x40)
        static let unpacked = ControlBits(rawValue: 0x20)

        /// MODB:MODA sit inverted in bits 4:3.
        var startMode: UInt32 { UInt32(~(rawValue >> 3) & 3) }
    }

    private enum Rates {
        static let dspClocksPerMicrosecond = 25
        static let dmaBytesPerMicrosecond = 8
    }

    init(model: CPUModel, turbo: Bool) {
        generation = model == .m68040 ? .m68040 : .m68030
        self.turbo = turbo
        dsp = DSP(externalWords: generation.externalWords)
    }

    // MARK: Guest-visible registers

    static func hostRegister(_ address: UInt32) -> Int { Int(address & 7) }

    mutating func readHostPort(_ address: UInt32) -> UInt8 {
        dsp.readHost(Self.hostRegister(address))
    }

    mutating func writeHostPort(_ value: UInt8, address: UInt32) {
        dsp.writeHost(value, register: Self.hostRegister(address))
    }

    mutating func writeControl(_ value: UInt8) {
        let next = ControlBits(rawValue: value)
        let wasRunning = control.contains(.running), runs = next.contains(.running)
        control = next
        guard wasRunning != runs else { return }
        atcFrameCounts.restart()
        if runs {
            dsp.start(mode: next.startMode)
            if generation == .m68030 { dsp.memoryEnabled = true }
        } else {
            dsp.reset()
            if generation == .m68030 { dsp.memoryEnabled = false }
        }
    }

    mutating func memoryEnable(scr2Byte3: UInt8) {
        guard generation == .m68040 else { return }
        let wanted = (scr2Byte3 & 0x20 != 0) == turbo
        if dsp.memoryEnabled != wanted { dsp.memoryEnabled = wanted }
    }

    mutating func reset(scr2Byte3: UInt8) {
        control = ControlBits(rawValue: 0)
        dsp.reset()
        atcFrameCounts.restart()
        memoryEnable(scr2Byte3: scr2Byte3)
    }

    // MARK: Interrupts toward the CPU

    func cpuInterrupts(scr2: [UInt8], bmapEnables: UInt8) -> (level3: Bool, level4: Bool) {
        let host = dsp.hostInterruptPending, transmit = dsp.transmitInterrupt
        if turbo { return (false, host || (transmit && scr2[1] & 0x80 != 0)) }
        guard scr2[3] & 0x40 != 0 else { return (host, false) }
        switch generation {
        case .m68040:
            return (false, (host && bmapEnables & 0x20 != 0) || (transmit && bmapEnables & 0x10 != 0))
        case .m68030:
            return (false, host || transmit)
        }
    }

    // MARK: Time

    func isActive(dmaReady: Bool) -> Bool {
        // A program parked on a wait for the host needs no time until the host comes,
        // so it no longer holds the 68040 to one-microsecond batches.
        (dsp.running && !dsp.parked) || (dsp.dmaRequest && dmaReady)
    }

    mutating func microsecond(dma: inout DMAController, ram: inout [UInt8], interrupts: inout UInt32) {
        dsp.run(clocks: Rates.dspClocksPerMicrosecond)
        let unpacked = control.contains(.unpacked)
        let link = DMALink(turbo: turbo, unpacked: unpacked)
        for _ in 0..<Rates.dmaBytesPerMicrosecond {
            guard dsp.dmaRequest, dma.dspReady else { break }
            if dsp.dmaBytesLeft == 0 { dsp.dmaBytesLeft = link.wordBytes(dmaMode: dsp.dmaMode) }
            dsp.dmaBytesLeft -= 1
            var ended = move(through: 7 - dsp.dmaBytesLeft, unpacked: unpacked, dma: &dma, ram: &ram, interrupts: &interrupts)
            if link.padsWords && dsp.dmaBytesLeft == 0 {
                ended = move(through: 4, unpacked: unpacked, dma: &dma, ram: &ram, interrupts: &interrupts) || ended
            }
            if ended && control.contains(.irqBAtBlockEnd) { dsp.setInterrupt(DSP.intIRQB, true) }
        }
    }

    /// How one DSP word maps onto memory bytes for the current transfer.
    private struct DMALink {
        let unpackedOnTurbo: Bool
        let padsWords: Bool

        /// Takes the board's turbo flag rather than the board: passing `self` from a
        /// mutating method copied the whole DSP every microsecond.
        init(turbo: Bool, unpacked: Bool) {
            unpackedOnTurbo = unpacked && turbo
            padsWords = unpacked && !turbo
        }

        func wordBytes(dmaMode: Int) -> Int { unpackedOnTurbo ? 4 : 4 - dmaMode }
    }

    /// One byte between memory and a host register; true when the DMA block ended.
    private mutating func move(through register: Int, unpacked: Bool, dma: inout DMAController,
                               ram: inout [UInt8], interrupts: inout UInt32) -> Bool {
        let intoDSP = dsp.dmaDirection == 2
        let outgoing: UInt8 = intoDSP ? 0 : dsp.readHost(register)
        let (incoming, blockEnd) = dma.dspByte(outgoing, toMemory: !intoDSP, ram: &ram, interrupts: &interrupts)
        if intoDSP {
            let wide = dsp.dmaMode == 2 && !unpacked
            dsp.writeHost(atcFrameCounts.pass(incoming, sixteenBitWords: wide), register: register)
        }
        return blockEnd
    }
}
