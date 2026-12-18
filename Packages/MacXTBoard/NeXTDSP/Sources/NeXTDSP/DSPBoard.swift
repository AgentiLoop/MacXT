// The board side of the DSP56001: host port, SCR2 DSP bits, memory switch, DMA bytes and CPU
// interrupt routing. Written from this module's CLEANROOM_SPEC.md (Part 3).
// Manual: DSP56000/DSP56001 Digital Signal Processor User's Manual (Motorola 1990) section 10, host
//   interface (10.2.3.2.6, DMA address counter); NeXT General Reference, Appendix E, "Details of
//   the DSP" (external memory images); NetBSD next68k cpu.h (NEXT_P_DSP, NEXT_I_DSP_3,
//   NEXT_I_DSP_4, NEXT_P_DSP_CSR). What the SCR2 and BMAP bits do, the sense of the memory
//   switch, the DMA byte layout and MacXT's clock scaling are in none of them
//   (CLEANROOM_SPEC.md 3.2-3.6, [compat]).
// The DSP is not on the sound output path (that is the KMS sound-out DMA); it is a general
// signal processor the guest loads programs into, for Music Kit, array processing or
// serial-port hardware (DSP_EMULATION.md).

import DSP
import EmulatorAudio
import NeXTDMA

/// The CPU board's half of the DSP56001 link: the host port window, the DSP bits of SCR2,
/// the external memory switch, byte-wise DMA between RAM and the host port, and the two
/// CPU interrupt lines the DSP can drive.
public struct DSPBoard {
    public private(set) var dsp: DSP56K
    public var atcFrameCounts = ATCFrameCounts()

    private let turbo: Bool
    /// SCR2 byte 0 as the guest last wrote it.
    private var control = ControlBits(rawValue: 0)

    private struct ControlBits: OptionSet {
        let rawValue: UInt8
        static let running = ControlBits(rawValue: 0x80)
        static let irqBAtBlockEnd = ControlBits(rawValue: 0x40)
        static let unpacked = ControlBits(rawValue: 0x20)

        /// MODB:MODA sit inverted in bits 4:3.
        var startMode: UInt32 { UInt32(~(rawValue >> 3) & 3) }
    }

    /// The real DSP56001 ran at 25 MHz with 8 DMA bytes a microsecond. MacXT raises both
    /// by the same factor as the board clock (50 or 66 MHz).
    private let dspClocksPerMicrosecond: Int
    private let dmaBytesPerMicrosecond: Int

    /// `clockMHz`: the board clock the machine runs, which the DSP's clock follows.
    public init(turbo: Bool, clockMHz: Int) {
        self.turbo = turbo
        dsp = DSP56K(externalWords: 32 * 1024)
        dspClocksPerMicrosecond = clockMHz
        dmaBytesPerMicrosecond = 8 * clockMHz / 25
    }

    /// The DSP's fast paths (the Score and its phrase compiler). Same results either way, so
    /// turned off only to compare against the interpreter.
    public mutating func setFastPaths(score: Bool, phraseCompiler: Bool) {
        dsp.scoreEnabled = score
        dsp.phraseCompilerEnabled = phraseCompiler
    }

    // MARK: Guest-visible registers

    @inlinable public static func hostRegister(_ address: UInt32) -> Int { Int(address & 7) }

    public mutating func readHostPort(_ address: UInt32) -> UInt8 {
        dsp.readHI(Self.hostRegister(address))
    }

    public mutating func writeHostPort(_ value: UInt8, address: UInt32) {
        dsp.writeHI(value, register: Self.hostRegister(address))
    }

    public mutating func writeControl(_ value: UInt8) {
        let next = ControlBits(rawValue: value)
        let wasRunning = control.contains(.running), runs = next.contains(.running)
        control = next
        guard wasRunning != runs else { return }
        atcFrameCounts.restart()
        if runs {
            dsp.launch(chipMode: next.startMode)
        } else {
            dsp.hardReset()
        }
    }

    public mutating func memoryEnable(scr2Byte3: UInt8) {
        let wanted = (scr2Byte3 & 0x20 != 0) == turbo
        if dsp.memoryEnabled != wanted { dsp.memoryEnabled = wanted }
    }

    public mutating func reset(scr2Byte3: UInt8) {
        control = ControlBits(rawValue: 0)
        dsp.hardReset()
        atcFrameCounts.restart()
        memoryEnable(scr2Byte3: scr2Byte3)
    }

    // MARK: Interrupts toward the CPU

    public func cpuInterrupts(scr2: [UInt8], bmapEnables: UInt8) -> (level3: Bool, level4: Bool) {
        let host = dsp.hostInterruptPending, transmit = dsp.transmitInterrupt
        if turbo { return (false, host || (transmit && scr2[1] & 0x80 != 0)) }
        guard scr2[3] & 0x40 != 0 else { return (host, false) }
        return (false, (host && bmapEnables & 0x20 != 0) || (transmit && bmapEnables & 0x10 != 0))
    }

    // MARK: Time

    /// Not inlined: put into the board's quiet-time getter (asked before every batch), the
    /// DSP's state was copied to the stack at each use.
    @inline(never) public var runsFree: Bool { mutating get {
        // A program parked on a wait for the host needs no time until the host comes,
        // so it no longer holds the 68040 to one-microsecond batches.
        dsp.isRunning && !dsp.parked
    } }

    @inline(never) public var waitsForDMA: Bool { mutating get { dsp.dmaPendingInPlace } }

    public func isActive(dmaReady: Bool) -> Bool { var board = self; return board.runsFree || (board.waitsForDMA && dmaReady) }

    public mutating func microsecond(dma: inout DMAController, ram: inout [UInt8], interrupts: inout UInt32) {
        dsp.tick(clocks: dspClocksPerMicrosecond)
        let unpacked = control.contains(.unpacked)
        let link = DMALink(turbo: turbo, unpacked: unpacked)
        for _ in 0..<dmaBytesPerMicrosecond {
            guard dsp.dmaPending, dma.dspReady else { break }
            if dsp.dmaBytesLeft == 0 { dsp.dmaBytesLeft = link.wordBytes(dmaMode: dsp.hostMode) }
            dsp.dmaBytesLeft -= 1
            var ended = move(through: 7 - dsp.dmaBytesLeft, unpacked: unpacked, dma: &dma, ram: &ram, interrupts: &interrupts)
            if link.padsWords && dsp.dmaBytesLeft == 0 {
                ended = move(through: 4, unpacked: unpacked, dma: &dma, ram: &ram, interrupts: &interrupts) || ended
            }
            if ended && control.contains(.irqBAtBlockEnd) { dsp.latchInterrupt(DSP56K.vecLineB, true) }
        }
    }

    /// Runs `count` owed microseconds with no DMA armed: what `count` calls of `microsecond`
    /// would do then (their DMA loop moves nothing), back to back.
    public mutating func catchUp(microseconds count: Int) {
        for _ in 0..<count {
            guard dsp.isRunning, !dsp.parked else { return }
            dsp.tick(clocks: dspClocksPerMicrosecond)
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
        let intoDSP = dsp.requestEnables == 2
        let outgoing: UInt8 = intoDSP ? 0 : dsp.readHI(register)
        let (incoming, blockEnd) = dma.dspByte(outgoing, toMemory: !intoDSP, ram: &ram, interrupts: &interrupts)
        if intoDSP {
            let wide = dsp.hostMode == 2 && !unpacked
            dsp.writeHI(atcFrameCounts.pass(incoming, sixteenBitWords: wide), register: register)
        }
        return blockEnd
    }
}
