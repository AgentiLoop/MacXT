import DSP

/// The NeXT board's side of its DSP: the host port in the device space, the bits of
/// System Control Register 2 that reset, start and configure the DSP, the bytes its DMA
/// channel moves, and its interrupt requests to the CPU. The processor itself is
/// `DSP`.
///
/// What this file is written from:
///
/// - Motorola DSP56000/DSP User's Manual (1990), Section 10.2: the eight host-side
///   registers the board maps (ICR, CVR, ISR, IVR, unused, RXH/TXH, RXM/TXM, RXL/TXL,
///   Figure 10-14); the direction of a DMA transfer — "setting TREQ sets the direction of
///   DMA transfer to be host to DSP" (10.2.3.2.3, Table 10-2); the word sizes HM1:HM0
///   choose (Table 10-3: 01 is 24 bits, 10 is 16, 11 is 8); and the register a DMA
///   transfer lands in (10.2.3.2.6), which is worth quoting, since this file walks the
///   registers the other way round and must come to the same order:
///
///       The HI register selected during a DMA transfer is determined by a 2-bit address
///       counter, which is preloaded with the value in HM1 and HMO. … The host address
///       bit (HA2) is forced to one during each DMA transfer. … After each DMA transfer
///       on the host data bus, the address counter is incremented to the next register.
///
///   Preloading the counter with HM and forcing HA2 high gives register 5, 6, 7 for a
///   24-bit word, 6, 7 for 16 bits and 7 alone for 8. `microsecond` counts the bytes of
///   the word down instead and takes register `7 - counter`, which is the same sequence.
///   INIT reloads the counter so that "the HI … begin[s] transferring data on a word
///   boundary rather than transferring only part of the first data word" (10.2.3.2.7);
///   `DSP` does that, and clears the counter here.
/// - NetBSD `sys/arch/next68k/include/cpu.h`: the host port at `NEXT_P_DSP` ($02008000
///   in the slot's device space, under the BMAP mirror), the channel's CSR at
///   `NEXT_P_DSP_CSR` ($020000D0), SCR2 at $0200D000, and the interrupt status bits
///   `NEXT_I_DSP_3` (bit 6, level 3), `NEXT_I_DSP_4` (bit 14, level 4) and
///   `NEXT_I_DSP_DMA` (bit 20, level 6).
/// - NeXT, "Details of the DSP" (General Reference, Appendix E): the external RAM's two
///   images, which `DSP.externalIndex` lays out, and its enable in SCR2.
///
/// Six particulars are in none of those, because they are the board's and not the chip's:
/// which SCR2 bits are the DSP's and what the mode bits mean, the 25 MHz DSP clock, the
/// order of the bytes in unpacked DMA, IRQB at the end of a DMA block, the BMAP enables
/// of the 68040 boards' level 4 interrupt, and the sense of the external-memory switch.
/// They were learned from how the hardware behaves — what NeXTSTEP writes and then relies
/// on — and each is pinned by a test rather than trusted:
///
/// - the mode bits and the start/reset bit: `dspRunsOnTheBus`, `scr2DSPBitsLatch…`;
/// - the unpacked byte order, both ways round: `dspUnpackedDMALayout`;
/// - the level 3 and level 4 routing with its BMAP enable: `dspRunsOnTheBus`;
/// - IRQB at a block's end: `dspBlockEndRaisesIRQBWhenAsked`, which runs an IRQB handler
///   inside the DSP and watches its host flags;
/// - the memory switch and its opposite senses: `dspExternalMemorySwitchHasOppositeSenses`;
/// - the clock: the four headless boots, and DarkForest's sample count.
///
/// NeXTSTEP 3.3 and OPENSTEP 4.2 boot and play sound through this file.
struct DSPBoard {
    private(set) var dsp: DSP
    private let turbo: Bool
    /// The 68040 boards switch the DSP's external memory with SCR2 byte 3; the 68030
    /// board's is on while the DSP is out of reset.
    private let memorySwitchedBySCR2: Bool
    /// Not hardware: see `ATCFrameCounts`.
    var atcFrameCounts = ATCFrameCounts()
    /// SCR2 byte 0 as last written.
    private var control: UInt8 = 0

    // SCR2 byte 0: the DSP's bits.
    private static let running: UInt8 = 0x80      // clear = the DSP is held in reset
    private static let blockEndIRQB: UInt8 = 0x40 // IRQB to the DSP when a DMA block ends
    private static let unpackedDMA: UInt8 = 0x20  // one longword of memory per 24-bit word
    private static let modeB: UInt8 = 0x10        // MODB and MODA pins, inverted
    private static let modeA: UInt8 = 0x08
    // SCR2 byte 1 (turbo boards): the TXD interrupt's enable.
    private static let txdInterruptEnable: UInt8 = 0x80
    // SCR2 byte 3: the DSP interrupt at level 4 instead of 3, and the memory switch.
    private static let interruptLevel4: UInt8 = 0x40
    private static let memoryEnable: UInt8 = 0x20
    // BMAP register $0C (68040 boards): the level 4 enables of HREQ and TXD.
    private static let bmapHREQ: UInt8 = 0x20, bmapTXD: UInt8 = 0x10

    /// DSP clocks per microsecond: the board's DSP runs at 25 MHz.
    private static let clocksPerMicrosecond = 25
    /// DMA bytes moved per microsecond at most.
    private static let dmaBytesPerMicrosecond = 8

    /// `model` picks the memory switch and the size of the external RAM: 32K words with
    /// the memory expansion of the 68040 boards, 8K on the 68030 board. The board then
    /// reports SCR2 byte 3 through `memoryEnable`.
    init(model: CPUModel, turbo: Bool) {
        self.turbo = turbo
        memorySwitchedBySCR2 = model == .m68040
        dsp = DSP(externalWords: model == .m68040 ? 32768 : 8192)
    }

    /// A board reset: the DSP back in reset, SCR2 as the board resets it.
    mutating func reset(scr2Byte3: UInt8) {
        control = 0
        dsp.reset()
        atcFrameCounts.restart()
        memoryEnable(scr2Byte3: scr2Byte3)
    }

    // MARK: Host port ($02008000–$02009FFF, eight bytes repeating)

    mutating func readHostPort(_ address: UInt32) -> UInt8 {
        dsp.readHost(Int(address & 7))
    }

    mutating func writeHostPort(_ value: UInt8, address: UInt32) {
        dsp.writeHost(value, register: Int(address & 7))
    }

    // MARK: SCR2

    /// SCR2 byte 0. The DSP leaves reset when bit 7 goes high, in the operating mode the
    /// inverted bits 4 and 3 give (MODB, MODA: 01 is the bootstrap through the host
    /// port, which NeXTSTEP uses), and goes back into reset when it goes low. The other
    /// bits are read when they matter.
    mutating func writeControl(_ value: UInt8) {
        let changed = control ^ value
        control = value
        guard changed & Self.running != 0 else { return }
        atcFrameCounts.restart()
        if value & Self.running != 0 {
            dsp.start(mode: UInt32(~(value >> 3)) & 3)
            if !memorySwitchedBySCR2 { dsp.memoryEnabled = true }
        } else {
            dsp.reset()
            if !memorySwitchedBySCR2 { dsp.memoryEnabled = false }
        }
    }

    /// SCR2 byte 3: on the 68040 boards bit 5 enables the external memory on turbo
    /// boards and disables it on the others.
    mutating func memoryEnable(scr2Byte3: UInt8) {
        guard memorySwitchedBySCR2 else { return }
        let enabled = (scr2Byte3 & Self.memoryEnable != 0) == turbo
        if dsp.memoryEnabled != enabled { dsp.memoryEnabled = enabled }
    }

    // MARK: Interrupts to the CPU

    /// The DSP's requests as the interrupt status register shows them: HREQ (and, where
    /// enabled, the TXD line) at level 4 on turbo boards and when SCR2 byte 3 asks for
    /// it — gated by BMAP $0C on the 68040 boards — otherwise HREQ at level 3.
    func cpuInterrupts(scr2: [UInt8], bmapEnables: UInt8) -> (level3: Bool, level4: Bool) {
        let hreq = dsp.hostInterrupt, txd = dsp.transmitInterrupt
        if turbo {
            return (false, hreq || (txd && scr2[1] & Self.txdInterruptEnable != 0))
        }
        if scr2[3] & Self.interruptLevel4 != 0 {
            if memorySwitchedBySCR2 {
                return (false, (hreq && bmapEnables & Self.bmapHREQ != 0) || (txd && bmapEnables & Self.bmapTXD != 0))
            }
            return (false, hreq || txd)
        }
        return (hreq, false)
    }

    // MARK: Time and DMA

    /// True while the DSP runs or its DMA has work: device time must step it every
    /// microsecond.
    func isActive(dmaReady: Bool) -> Bool {
        dsp.running || (dsp.dmaRequest && dmaReady)
    }

    /// One microsecond: 25 DSP clocks, then up to eight bytes between the host port's
    /// data registers and memory while the DSP requests DMA and the channel has room.
    ///
    /// The HI's DMA address counter (UM 10.2.3.2.6) selects TXH/RXH, TXM/RXM then TXL/RXL
    /// for a 24-bit word, the middle and low bytes for 16 bits, the low byte alone for 8;
    /// `dsp.dmaAddressCounter` holds the bytes left in the current word. In the board's
    /// unpacked mode a word occupies a longword of memory: on turbo boards the padding
    /// byte comes first, on the other boards after the three data bytes; the unused
    /// register 4 supplies and absorbs it.
    mutating func microsecond(dma: inout DMAController, ram: inout [UInt8], interrupts: inout UInt32) {
        dsp.run(clocks: Self.clocksPerMicrosecond)
        let unpacked = control & Self.unpackedDMA != 0
        var budget = Self.dmaBytesPerMicrosecond
        while budget > 0, dsp.dmaRequest, dma.dspReady {
            budget -= 1
            if dsp.dmaAddressCounter == 0 {
                dsp.dmaAddressCounter = unpacked && turbo ? 4 : 4 - dsp.dmaMode
            }
            dsp.dmaAddressCounter -= 1
            dmaByte(register: 7 - dsp.dmaAddressCounter, unpacked: unpacked, dma: &dma, ram: &ram, interrupts: &interrupts)
            if unpacked && !turbo && dsp.dmaAddressCounter == 0 {
                dmaByte(register: 4, unpacked: unpacked, dma: &dma, ram: &ram, interrupts: &interrupts)
            }
        }
    }

    /// One byte through host register `register`: from the port to memory, or from
    /// memory to the port when TREQ selects host-to-DSP (UM Table 10-2). The last byte
    /// of a DMA block raises IRQB when SCR2 asks for it.
    private mutating func dmaByte(register: Int, unpacked: Bool, dma: inout DMAController,
                                  ram: inout [UInt8], interrupts: inout UInt32) {
        let toDSP = dsp.dmaDirection == 2
        let outgoing = toDSP ? 0 : dsp.readHost(register)
        let (incoming, blockEnd) = dma.dspByte(outgoing, toMemory: !toDSP, ram: &ram, interrupts: &interrupts)
        if toDSP {
            let sixteenBitWords = dsp.dmaMode == 2 && !unpacked
            dsp.writeHost(atcFrameCounts.pass(incoming, sixteenBitWords: sixteenBitWords), register: register)
        }
        if blockEnd && control & Self.blockEndIRQB != 0 { dsp.setInterrupt(DSP.intIRQB, true) }
    }
}
