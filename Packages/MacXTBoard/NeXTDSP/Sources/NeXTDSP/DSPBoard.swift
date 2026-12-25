// The board's side of its Motorola DSP56001: the host port at $02008000, the DSP's bits of
// system control register 2, the switch of the DSP's own memory, DMA between main memory and
// the host port, and the DSP's interrupt to the CPU.
// Manual: Motorola, DSP56000/DSP56001 Digital Signal Processor User's Manual (1990): the host
//   interface (section 10) — HREQ in interrupt and in DMA mode, the three DMA modes and which
//   of the data registers each uses, TREQ and RREQ as the direction — and the operating modes
//   the chip takes from MODA and MODB as its reset is released.
// NeXT's own, for everything the board adds:
//   - the names of the bits: the tables of the ROM monitor's `s` command (DSPreset, DSPblock,
//     DSPunpk, DSPb, DSPa, and on a turbo board DSPtxdint and DSPmemen);
//   - what is done with them: NeXT's kernel (NeXTSTEP 3.3 /sdmach, read with its own symbols):
//     dsp_dev_reset_chip, the routine that enables and disables the DSP's interrupt
//     ($04090DF8), the start of a DMA transfer ($040908BC) and the driver's protocols in
//     dsp_dev_new_proto;
//   - NeXT's documentation: "Details of the DSP" (8K words of private memory in two images,
//     with an enable of its own in SCR2), DSP_MODE32 ("3 bytes per element, right-justified
//     in 4"), and that booting the DSP leaves its external memory as it was.
// Which rule rests on which, and what was measured, is in this module's CLEANROOM_SPEC.md.
// The DSP is not on the sound output path (that is the sound out DMA channel): it is a
// processor the guest loads programs into, to unpack compressed sounds among other things
// (Documentation/DSP_EMULATION.md).

import DSP56003
import EmulatorAudio
import NeXTDMA
import os

private let log = Logger(subsystem: "com.agentiloop.MacXT", category: "DSP")

public struct DSPBoard {
    public enum Unsupported: Error, CustomStringConvertible {
        case unpackedDMA
        case bothDirections
        public var description: String {
            switch self {
            case .unpackedDMA:
                "Unimplemented unpacked (32-bit) DSP DMA on a board that is not turbo: NeXT's kernel calls it broken there"
            case .bothDirections:
                "Unimplemented DSP DMA with TREQ and RREQ both set: Motorola leaves it undefined"
            }
        }
    }

    public private(set) var dsp: DSP56K
    /// MacXT's own filter on sound data going to the DSP (EmulatorAudio).
    public var atcFrameCounts = ATCFrameCounts()

    /// The last thing a DSP program did that the processor package does not emulate, which
    /// stopped the DSP. Kept when the guest resets the DSP; the machine's reset clears it.
    public private(set) var fault: String?

    /// MacXT's own: a DSP56003 in its native modes in place of the board's DSP56001, from the
    /// next time the chip leaves reset (Documentation/DSP_EMULATION.md).
    public var nativeDSP56003 = false

    private let turbo: Bool

    /// The DSP's bits of system control register 2 by the names the ROM's monitor gives them,
    /// as they lie in the register's top byte.
    private enum Control {
        /// Clear, the DSP is held in reset ("DSPreset" is shown while the bit is 0).
        static let run: UInt8 = 0x80
        /// "DSPblock": kept; the kernel sets it for the driver's simple DMA protocol.
        static let block: UInt8 = 0x40
        /// "DSPunpk": a 24-bit word travels as four bytes of main memory.
        static let unpacked: UInt8 = 0x20
        /// "DSPb" and "DSPa": the chip's MODB and MODA pins, pulled low by a set bit.
        static let modeB: UInt8 = 0x10
        static let modeA: UInt8 = 0x08
    }
    private var control: UInt8 = 0

    /// The host port's DMA address counter (Motorola: two bits, in place of HA1 and HA0).
    private var addressCounter = 0
    /// A byte of the element has moved and its low byte has not.
    private var elementUnderWay = false
    /// The byte before an unpacked word's three has moved.
    private var leadingByteMoved = false

    /// The private memory's words while the switch has it off.
    private var keptMemory: [UInt32]?
    private static let memoryWords = 8192

    /// MacXT's own: the DSP is given as many clocks a microsecond as the board's clock has
    /// megahertz.
    private let clocksPerMicrosecond: Int

    /// `clockMHz`: the board clock the machine runs.
    public init(turbo: Bool, clockMHz: Int) {
        self.turbo = turbo
        dsp = DSP56K(externalWords: Self.memoryWords)
        clocksPerMicrosecond = clockMHz
    }

    /// The DSP's fast paths (the Score and its phrase compiler). Same results either way, so
    /// turned off only to compare against the interpreter.
    public mutating func setFastPaths(score: Bool, phraseCompiler: Bool) {
        dsp.scoreEnabled = score
        dsp.phraseCompilerEnabled = phraseCompiler
    }

    // MARK: The host port

    /// The host interface register a device address selects: eight bytes at $02008000.
    public static func hostRegister(_ address: UInt32) -> Int? {
        let offset = address &- 0x0200_8000
        return offset < 8 ? Int(offset) : nil
    }

    public mutating func readHostPort(_ register: Int) -> UInt8 {
        dsp.readHI(register)
    }

    /// A write of the ICR (register 0) can load the DMA address counter. Motorola: INIT
    /// loads it with HM1 and HM0, after the element under way if there is one, and a change
    /// of HM1 and HM0 by itself does not. Taken beyond that: out of a DMA mode the counter
    /// follows the two bits, so the write that selects a DMA mode loads it (NeXT's kernel
    /// starts its transfers so, without INIT; CLEANROOM_SPEC.md 3.6).
    public mutating func writeHostPort(_ value: UInt8, register: Int) {
        let wasDMA = dsp.hostMode != 0
        dsp.writeHI(value, register: register)
        guard register == 0 else { return }
        if dsp.hostMode == 0 || !wasDMA || (value & 0x80 != 0 && !elementUnderWay) { rewindAddressCounter() }
    }

    // MARK: System control register 2

    /// The register's top byte was written. When the run bit rises the chip leaves reset in
    /// the mode its two pins show; when it falls the chip is reset.
    public mutating func writeControl(_ value: UInt8) {
        let ran = control & Control.run != 0, runs = value & Control.run != 0
        control = value
        guard ran != runs else { return }
        atcFrameCounts.restart()
        guard runs else {
            dsp.powerOnReset()
            rewindAddressCounter()
            return
        }
        let pinA: UInt32 = value & Control.modeA == 0 ? 1 : 0
        let pinB: UInt32 = value & Control.modeB == 0 ? 2 : 0
        let mode = pinB | pinA
        if nativeDSP56003 {
            // Its bootstrap from the host is mode 5; the board has no third mode pin.
            dsp.launchNative(chipMode: mode == 1 ? 5 : mode, splitsExternalXY: true)
        } else {
            dsp.launch(chipMode: mode)
        }
    }

    /// The register's low byte was written: bit 5 switches the DSP's private memory. Set, it
    /// is on on a turbo board ("DSPmemen") and off on the others. Off, the memory keeps what
    /// it holds.
    public mutating func memoryEnable(scr2Byte3: UInt8) {
        let on = (scr2Byte3 & 0x20 != 0) == turbo
        guard dsp.memoryEnabled != on else { return }
        if on {
            dsp.memoryEnabled = true
            // The words lie in the P space from $2000 (NeXT's "image 1").
            for (index, word) in (keptMemory ?? []).enumerated() where word != 0 {
                dsp.writeWord(DSP56K.pMemory, UInt32(Self.memoryWords + index), word)
            }
            keptMemory = nil
        } else {
            keptMemory = (0..<Self.memoryWords).map { dsp.programWord(Self.memoryWords + $0) }
            dsp.memoryEnabled = false
        }
    }

    /// The machine's reset.
    public mutating func reset(scr2Byte3: UInt8) {
        control = 0
        fault = nil
        dsp.powerOnReset()
        rewindAddressCounter()
        atcFrameCounts.restart()
        memoryEnable(scr2Byte3: scr2Byte3)
    }

    // MARK: The interrupt to the CPU

    /// Whether the DSP asks for its interrupt (level 4, NeXT's I_DSP). Two things can ask: the
    /// host port's HREQ while the port is not in a DMA mode, and the DSP's TXD pin held low.
    /// `scr2` is the register's four bytes, most significant first; `bmap` is byte 12 of the
    /// BMAP chip of a board that is not turbo.
    public func interruptsCPU(scr2: [UInt8], bmap: UInt8) -> Bool {
        let request = dsp.hostInterruptPending, pin = dsp.transmitInterrupt
        // A turbo board: HREQ always; the pin behind "DSPtxdint".
        if turbo { return request || (pin && scr2[1] & 0x80 != 0) }
        // The others: HREQ behind bit 6 of the register and bit 5 of the BMAP byte, which the
        // kernel sets together and clears together; the pin behind bit 4 of the BMAP byte.
        return (request && scr2[3] & 0x40 != 0 && bmap & 0x20 != 0) || (pin && bmap & 0x10 != 0)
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

    /// Runs the DSP for a microsecond. A fault stops it, so each is noted once.
    private mutating func tick() {
        guard dsp.isRunning else { return }
        dsp.tick(clocks: clocksPerMicrosecond)
        if !dsp.isRunning { noteFault() }
    }

    @inline(never) private mutating func noteFault() {
        guard let reason = dsp.executionFault else { return }
        let address = String(dsp.faultAddress ?? 0, radix: 16), word = String(dsp.faultInstruction ?? 0, radix: 16)
        let text = "\(reason) at P:$\(address), instruction $\(word)"
        fault = text
        log.error("DSP stopped: \(text, privacy: .public)")
    }

    /// One microsecond: the DSP runs, then the DMA channel serves the host port for as long
    /// as the port asks and the channel has bytes or room. The port holds one word each way
    /// beside the one the DSP has, so no more than two elements can move before the DSP has
    /// run again.
    public mutating func microsecond(dma: inout DMAController, ram: inout [UInt8], interrupts: inout UInt32) throws {
        tick()
        for _ in 0..<8 {
            guard dsp.dmaPending, dma.dspReady else { break }
            try strobe(dma: &dma, ram: &ram, interrupts: &interrupts)
        }
    }

    /// Runs `count` owed microseconds with no DMA armed: what `count` calls of `microsecond`
    /// would do then (their DMA loop moves nothing), back to back.
    public mutating func catchUp(microseconds count: Int) {
        for _ in 0..<count {
            guard dsp.isRunning, !dsp.parked else { return }
            tick()
        }
    }

    // MARK: DMA

    /// The host port's DMA address counter stands at an element's first register and no
    /// unpacked word is under way. The counter is the chip's; it is kept here because the
    /// board's DMA channel is what strobes it.
    private mutating func rewindAddressCounter() {
        addressCounter = dsp.hostMode
        elementUnderWay = false
        leadingByteMoved = false
    }

    /// A 24-bit element with "DSPunpk" set takes a fourth byte of main memory, which the
    /// kernel asks for in its 32-bit mode and in no other.
    private func elementIsUnpacked() throws -> Bool {
        guard control & Control.unpacked != 0, dsp.hostMode == 1 else { return false }
        guard turbo else { throw Unsupported.unpackedDMA }
        return true
    }

    /// One strobe of the DMA channel: a byte between main memory and the host port.
    /// Motorola: the register is 4 + the address counter (HA2 forced to 1, the counter for
    /// HA1 and HA0); the counter is loaded with HM1 and HM0, counts up after each byte and,
    /// at the low data register (7), is loaded again. So a 24-bit element passes through
    /// registers 5, 6, 7, a 16-bit one through 6, 7 and an 8-bit one through 7. TREQ alone
    /// is host to DSP, RREQ alone DSP to host; both together Motorola leaves undefined.
    /// NeXT's unpacked word has a byte before its three that is not the port's: 0 from the
    /// DSP, dropped on the way to it ("right-justified in 4").
    private mutating func strobe(dma: inout DMAController, ram: inout [UInt8], interrupts: inout UInt32) throws {
        let toDSP: Bool
        switch dsp.requestEnables {
        case 1: toDSP = false
        case 2: toDSP = true
        default: throw Unsupported.bothDirections
        }
        if !elementUnderWay, !leadingByteMoved, try elementIsUnpacked() {
            leadingByteMoved = true
            _ = dma.dspByte(0, toMemory: !toDSP, ram: &ram, interrupts: &interrupts)
            return
        }
        let register = 4 + addressCounter
        if toDSP {
            let byte = dma.dspByte(0, toMemory: false, ram: &ram, interrupts: &interrupts).byte
            dsp.writeHI(atcFrameCounts.pass(byte, sixteenBitWords: dsp.hostMode == 2), register: register)
        } else {
            _ = dma.dspByte(dsp.readHI(register), toMemory: true, ram: &ram, interrupts: &interrupts)
        }
        if addressCounter == 3 {
            rewindAddressCounter()
        } else {
            addressCounter += 1
            elementUnderWay = true
        }
    }
}
