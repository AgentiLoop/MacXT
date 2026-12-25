# NeXTDSP — Behavioural Specification (re-derived December 2026)

Subject: the module `NeXTDSP` of `Packages/MacXTBoard`: a NeXT CPU board's side of its
Motorola DSP56001, `DSPBoard`. It owns the processor (the package `DSP56003`) and connects it to the
board: the host port at `$02008000`, the DSP's bits of system control register 2 (SCR2), the
switch of the DSP's private memory, DMA between main memory and the host port, and the DSP's
interrupt to the CPU.

This document replaces the specification that was taken from the earlier code. Its rules come
from these places, and each rule says which:

- **[Motorola]** *DSP56000/DSP56001 Digital Signal Processor User's Manual* (1990): the host
  interface (section 10) and the operating modes.
- **[ROM]** the tables of the ROM monitor's `s` command, which name every field of SCR2 and of
  the interrupt registers on both kinds of board (MacXTMachine's specification, 6.2).
- **[kernel]** NeXT's kernel, `/sdmach` on the NeXTSTEP 3.3 disk, read under the names of its
  own symbol table: `dsp_dev_reset_chip` (`$040907C4`), `dsp_dev_new_proto`, the DSP's
  interrupt routine (`$0408F6C6`), and three routines the table does not name: the one that
  lets the DSP's interrupt through or stops it (`$04090DF8`), the start of a DMA transfer
  (`$040908BC`), and the end of one.
- **[NeXT doc]** NeXT's documentation on the NeXTSTEP 3.3 Developer disc: "Details of the DSP"
  (*General Reference*, Appendix E), the sound driver's functions (`DSP_MODE8` …
  `DSP_MODE2416`, booting the DSP), `sound/snddriver_client.h`, NeXT's `m68k/intr.h`.
- **[NeXT DSP code]** the DSP programs NeXT's sound library loads (`/usr/lib/sound/*.snd`).
- **[measured]** what the systems were seen to do: Part 4.
- **[MacXT]** MacXT's own choice where the hardware leaves one open (time, above all).

A rule none of them settles is **[assumed]** and says what was assumed.

Notation: `$` marks hexadecimal; bit 0 is the least significant. HREQ is the host port's
request line; TXD is the DSP's serial transmit pin, used as an output.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/NeXTDSP/DSPBoard.swift` | The value type `DSPBoard`. |
| `Tests/NeXTDSPTests/DSPBoardTests.swift` | Part 5. |

It depends on `DSP56003` (the processor, an external package with its own specification),
`EmulatorAudio` (`ATCFrameCounts`, MacXT's filter on compressed sound going to the DSP) and
`NeXTDMA` (`DMAController`: `dspReady`, `dspByte`).

## Part 2 — Public interface

```
public struct DSPBoard {
    public enum Unsupported: Error, CustomStringConvertible { case unpackedDMA, bothDirections }
    public private(set) var dsp: DSP56K
    public var atcFrameCounts: ATCFrameCounts
    public private(set) var fault: String?
    public init(turbo: Bool, clockMHz: Int)
    public mutating func setFastPaths(score: Bool, phraseCompiler: Bool)
    public static func hostRegister(_ address: UInt32) -> Int?
    public mutating func readHostPort(_ register: Int) -> UInt8
    public mutating func writeHostPort(_ value: UInt8, register: Int)
    public mutating func writeControl(_ value: UInt8)
    public mutating func memoryEnable(scr2Byte3: UInt8)
    public mutating func reset(scr2Byte3: UInt8)
    public func interruptsCPU(scr2: [UInt8], bmap: UInt8) -> Bool
    public var runsFree: Bool { mutating get }
    public var waitsForDMA: Bool { mutating get }
    public func isActive(dmaReady: Bool) -> Bool
    public mutating func microsecond(dma: inout DMAController, ram: inout [UInt8], interrupts: inout UInt32) throws
    public mutating func catchUp(microseconds count: Int)
}
```

`turbo` selects a turbo board's variants below. `clockMHz` is the DSP's own clock, 25 on every board [MacXT2; no document held gives it]; before
24 December 2026 it was the board clock the machine
runs. `scr2` is the register's four bytes, most significant first; `bmap` is byte 12 of the
BMAP chip, which only the boards that are not turbo have.

## Part 3 — Behaviour

### 3.1 The host port

Eight bytes at `$02008000`: the DSP56001's host interface registers 0 to 7 (ICR, CVR, ISR,
IVR, an unused one, and the three data bytes) [Motorola; kernel: every access is the port's
base with an offset of 0 to 7; measured: offsets 0–3 and 5–7 are used, nothing beyond].
`hostRegister` answers the register for those eight addresses and nil for any other.
`readHostPort` and `writeHostPort` are the processor's host-side read and write.

### 3.2 The DSP's bits of SCR2's top byte

By the names of the ROM monitor's table [ROM]:

| Bit (register / byte) | Name | Here |
|---|---|---|
| 31 / 7 | DSPreset, shown while the bit is 0 | clear: the DSP is held in reset; set: it runs |
| 30 / 6 | DSPblock | kept; no effect (4.4) |
| 29 / 5 | DSPunpk | unpacked DMA, 3.6 |
| 28 / 4 | DSPb | the chip's MODB pin: low while the bit is set |
| 27 / 3 | DSPa | the chip's MODA pin: low while the bit is set |

`writeControl(value)` takes the byte. When bit 7 rises the processor leaves reset in the
operating mode its two pins show, MODB:MODA [Motorola: the chip takes its mode from the pins
as reset is released]; when it falls the processor is reset. Either way MacXT's sound filter
starts afresh. A write that leaves bit 7 as it was changes nothing but the stored byte.

That a set bit means a low pin follows from the kernel's own sequence [kernel
`dsp_dev_reset_chip`]: it clears the five bits, sets DSPb, sets bit 31, clears DSPb, and then
loads a program through the host port — the chip's mode 1, the bootstrap from the host, which
is MODA high and MODB low [Motorola].

### 3.3 The switch of the DSP's private memory

NeXT's appendix gives the DSP 8K words of private RAM and says that SCR2 has a further enable
for it [NeXT doc, Details of the DSP]. The processor is made with 8192 words of
external memory; their two images in the DSP's address spaces are the `DSP56003` package's, after
the same appendix.

`memoryEnable(scr2Byte3:)` takes SCR2's low byte. Bit 5 set, the memory is on on a turbo
board — the ROM's table names the bit DSPmemen there — and off on the others; clear, the
other way round [kernel `dsp_dev_reset_chip`: around the reset it sets the bit on a board with
the older DMA chip and clears it on a turbo board, and afterwards the reverse].

Switched off, the memory is not reached by the DSP and keeps its contents: they are there
again when it is switched on ("Booting the DSP clears neither external memory nor on-chip data
memory" [NeXT doc], and the kernel switches the memory off and on at every boot of the DSP).
What the DSP reads at an external address meanwhile is the `DSP56003` package's rule (0).

`reset(scr2Byte3:)`, the machine's reset: the stored control byte 0, the processor reset, the
filter afresh, `fault` cleared, the switch from the byte given. `init` leaves the switch to its caller.

### 3.4 The interrupt to the CPU

`interruptsCPU(scr2:bmap:)` answers whether the DSP asks for its interrupt, bit 14 of the
interrupt status at level 4 [NeXT doc `m68k/intr.h`: `I_DSP`; kernel: the DSP's routine is
installed for that bit alone]. Two things can ask:

- HREQ while the host port is in interrupt mode [Motorola: in a DMA mode HREQ is the request
  to the DMA channel instead].
- TXD driven low by the DSP's program.

On a turbo board HREQ always asks, and TXD asks while SCR2 bit 23 is set — "DSPtxdint" in the
ROM's table [kernel `dsp_dev_new_proto`: it sets that bit for a protocol flag on a turbo
board]. On the other boards HREQ asks while SCR2 bit 6 and bit 5 of BMAP byte 12 are both set,
and TXD while bit 4 of the BMAP byte is set [kernel: the routine at `$04090DF8` sets the two
together to let the interrupt through and clears the two to stop it, on these boards only; for
the same protocol flag `dsp_dev_new_proto` sets bit 4 of the BMAP byte].

### 3.5 Time [MacXT]

`microsecond`: the processor runs `clockMHz` clocks, then DMA moves bytes (3.6) while the
host port requests one in a DMA mode and the channel is ready, at most eight: the port holds
one word each way beside the one the DSP has, so no more than two elements can move before
the DSP has run again [Motorola for the double buffering; the bound is MacXT's].

`runsFree`: the processor is out of reset and not parked on a wait for the host.
`waitsForDMA`: the host port requests in a DMA mode. `isActive(dmaReady:)` = runs free, or
waits for DMA and the channel is ready. `catchUp(microseconds:)` runs that many microseconds
of the processor alone, stopping when it no longer runs free; with no DMA channel armed it
leaves the DSP where as many calls of `microsecond` would.

A program that does something the processor package does not implement stops the DSP. `fault`
then says what, where and at which instruction, and the same line goes to the Mac's log
once. The guest's reset of the DSP leaves `fault`; the machine's reset clears it [MacXT].

### 3.6 DMA

A transfer is to the DSP when the port's request enables are TREQ alone and from it when they
are RREQ alone [Motorola, table 10-2; kernel `$040908BC`: 1 or 2 by the direction, with the
ICR's bits `$18` kept, and never both]. TREQ and RREQ together in a DMA mode are refused with
`Unsupported.bothDirections` [Motorola: "Undefined (Illegal)"; no guest was seen to write it].

Which register a byte passes through is the port's DMA address counter [Motorola, 10.2.3.2.6
and 10.2.3.2.7]: two bits that stand for the port's HA1 and HA0 while the DMA channel strobes
it, with HA2 forced to 1, so the register is 4 + the counter. The counter is loaded with HM1
and HM0, counts up after each byte, and at the low data register (7) is loaded again instead.
So an element takes

- three, two or one bytes of main memory in the port's 24-bit, 16-bit and 8-bit DMA modes
  (HM 1, 2, 3: registers 5 6 7, 6 7, 7) [Motorola], which the kernel selects for its element
  sizes 3, 2 and 1 [kernel: `$20`, `$40`, `$60` in the ICR];
- four bytes for a 24-bit element with DSPunpk set, on a turbo board: NeXT's `DSP_MODE32`,
  "3 bytes per element, right-justified in 4" [NeXT doc; kernel: for that mode alone it sets
  DSPunpk, with the 24-bit mode]. The first of the four is not the port's and does not move
  the counter: 0 on the way from the DSP, dropped on the way to it. On a board that is not
  turbo the transfer is refused with `Unsupported.unpackedDMA`: there the kernel prints
  "Attempt to use broken 32-bit unpacked DSP DMA", and how it is broken is not known.

DSPunpk with the 16-bit or 8-bit mode changes nothing [assumed: the kernel sets the bit with
the 24-bit mode only and leaves it standing through a later 16-bit or 8-bit transfer].

When the counter is loaded, beside the end of each element:

- by INIT (bit 7 of a write of the ICR), once the element under way has ended [Motorola];
- not by a change of HM1 and HM0 from one DMA mode to another: the next element still passes
  through the registers of the mode before [Motorola: "the DMA counter will point to the
  wrong data register immediately after HM1 and HM0 are changed"];
- by the write that takes the port out of interrupt mode into a DMA mode, and by any write in
  interrupt mode [assumed: out of a DMA mode the counter follows HM1 and HM0]. Motorola's text
  has INIT alone load it. NeXT's kernel starts a transfer of any element size (`$040908BC`,
  the writes at `$04090A1E`–`$04090ABC`) with a write of the mode and the direction without
  INIT, after writes in interrupt mode, and before a transfer to the DSP of 16-bit or 8-bit
  elements it clears by hand the transmit bytes those modes do not write
  (`$040909A4`–`$040909D2`): it takes the first element to pass through the mode's
  registers alone. Measured (December 22, 2026; the `sndplay` start of Part 4, NeXTSTEP 3.3,
  NeXTcube and NeXTstation Turbo Color): with INIT alone loading the counter, each of the 14
  transfers from the DSP began with a byte at register 4 and one at register 5 before its
  16-bit elements, and other bytes were played (85,870 bytes that are not 0 of 137,984,
  against 85,886); the registers and the picture at the end were the same. With the rule
  kept here the bytes played are those of the earlier model, which counted an element's
  bytes down, on both boards. In these two starts the guest asked for no transfer to the DSP
  (`$42` was not written to the ICR), so that direction rests on the module's tests.
- by a reset of the chip or of the machine.

The counter is the chip's; the board keeps it because its DMA channel is what strobes it.

A byte to the DSP passes MacXT's sound filter first (`ATCFrameCounts.pass`, told whether the
port is in its 16-bit mode). Each byte is one `DMAController.dspByte`, which moves the
channel's pointer and ends the channel's block at its limit.

## Part 4 — Evidence

Logged in a scratch copy of MacXT: every access to the host port by register (with the value
for registers 0–3), every change of the DSP's bits in SCR2 and of BMAP byte 12, every byte of
DSP DMA with the port's mode, the direction and the two DMA bits of SCR2, every change of
the DSP's interrupt, and a checksum of every byte the sound out converter played.

The systems were made to use the DSP by a line added to their `/etc/rc.local` (typed at the
single-user shell): a minute after the start, `sndplay` of six sounds — compressed mono and
stereo (formats NeXT's library unpacks on the DSP), 8 kHz mu-law, 22 kHz mono, and a stereo
one that needs no DSP — and, on a second disk, `sndrecord -d`, which puts the driver into its
"simple DMA" protocol. NeXTSTEP 3.3 and OPENSTEP 4.2 on the NeXTcube, NeXTstation Color,
NeXTcube Turbo and NeXTstation Turbo Color. Raw logs, the kernel's routines as disassembled
and the harness: `~/Documents/MacXT-provenance/evidence/ds`.

### 4.1 What the guests do

| | Seen |
|---|---|
| a boot of the DSP (12 in the NeXTSTEP run) | SCR2 top byte: the five bits cleared, `$10`, `$90`, `$80`; low byte bit 5 toggled around it in the board's sense; ICR ← 0; then the program's words through registers 5, 6 and 7 (34,000 writes of each in the run) |
| host port | registers 0, 1, 2, 3, 5, 6, 7 at `$02008000`–`$02008007`; no other address |
| DMA | the 16-bit mode only: 98,304 bytes to the DSP and 632,832 from it (NeXTSTEP), 199 blocks; DSPunpk and DSPblock never set |
| the interrupt, boards that are not turbo | SCR2 bit 6 and BMAP byte 12 bit 5 set and cleared together, 216 times; the interrupt 424 times |
| the interrupt, turbo boards | 424 times; no enable written |
| TXD | never low |
| `sndrecord -d` | SCR2 top byte `$C0`: DSPblock with the DSP running; no byte of DMA (the DSP's serial port has no source) |
| sound | the same 678,656 bytes played on the four boards under NeXTSTEP, and the same 596,736 under OPENSTEP |

### 4.2 NeXT's routines

- `dsp_dev_reset_chip`: SCR2 &= `$07FFFFFF`; bit 5 set (older DMA chip) or cleared (turbo);
  bit 28 set; bit 31 set; bit 28 cleared; bit 5 the other way; ICR ← 0.
- `$04090DF8` (argument 0 lets the interrupt through): on a board with the older DMA chip,
  SCR2 bit 6; where there is a BMAP chip, bit 5 of its byte 12. On a turbo board, nothing.
- `dsp_dev_new_proto`: for the protocol "simple DMA" (`SNDDRIVER_DSP_PROTO_S_DMA`) it sets
  SCR2 bit 30, stops the DSP's interrupt and puts the port into a DMA mode with RREQ; leaving
  the protocol it clears bits 30 and 29. For a protocol flag `$400` it sets SCR2 bit 23 on a
  turbo board and bit 4 of BMAP byte 12 where there is a BMAP chip.
- `$040908BC`, the start of a DMA transfer: for element sizes 1 and 2 to the DSP it waits for
  TRDY and clears the transmit bytes the mode does not write; ICR ← the mode, the direction
  and HF1. Mode 3: SCR2 bit 29 cleared, 24-bit mode. Mode 4: bit 29 set, 24-bit mode, and on
  a board with the older DMA chip the message quoted in 3.6.
- The DSP's interrupt routine reads bit 7 of the ISR (HREQ) and works from the port's
  registers.

### 4.3 One rule at a time

Each rule of the earlier module was taken out or changed by itself and the runs repeated
(NeXTSTEP on the NeXTcube and the NeXTstation Turbo Color, OPENSTEP on the NeXTstation Color
and the NeXTcube Turbo). In every case the picture at the end was the same pixel for pixel and
the bytes played were the same, with the same count of DMA bytes and blocks.

| Changed | |
|---|---|
| 8192 words of private memory instead of 32768 | same |
| the memory always on | same |
| no interrupt at level 3 (bit 6) from HREQ while SCR2 bit 6 is clear | same; it had been raised 205 times in a NeXTSTEP run on a board that is not turbo, with nobody listening |
| HREQ at level 4 whatever SCR2 bit 6 says; or whatever the BMAP byte says | same |
| no interrupt on the DSP's IRQB line when a DMA block ends | same (DSPblock was never set while bytes moved) |
| no TXD interrupt | same (never low) |
| 1, 2, 4 or 40 DMA bytes a microsecond at most, instead of 16 or 21 | same bytes; from 4 upward the same interrupts too |

### 4.4 DSPblock

The kernel sets the bit for the simple DMA protocol and for nothing else. The earlier module
answered it with an interrupt on the DSP's IRQB line when a DMA block ended; nothing held
gives the bit that meaning. NeXT's own DSP program for the protocol
(`/usr/lib/sound/dsprecord.snd`) and the nine beside it have nothing at the IRQB vector
(P:`$000A` and `$000B` are 0 in all ten) [NeXT DSP code]. The bit is kept and does nothing.

### 4.5 The earlier model and this one

Gone: 32768 words of private memory (8192, as NeXT documents the machines); the repeats of the
host port through `$02008000`–`$02009FFF`; the level 3 interrupt; the IRQB at a block's end;
unpacked DMA on a board that is not turbo, which laid a word out as its three bytes and a
fourth after them; the fourth byte of every element, whatever the mode, with DSPunpk on a
turbo board; a cap on DMA bytes that grew with the board's clock. New: the memory keeps its
contents across the switch. On a board that is not turbo the DSP's TXD asks behind bit 4 of
the BMAP byte alone, as the kernel sets it.

Compared with the earlier module, final code, ten runs (the four boards under both systems,
and the recording disk on two): the same picture pixel for pixel, the same bytes played, the
same count of DMA bytes, of interrupts and of host port accesses in every one.

### 4.6 Assumed

- What the DSP reads from its private memory while it is switched off.
- DSPunpk with the 16-bit or 8-bit mode (3.6).
- DSPb and DSPa once the DSP runs: the pins are then the chip's IRQB and IRQA; the kernel
  clears DSPb at once and nothing is done with them here.

## Part 5 — Tests

`DSPBoardTests.swift` drives the board as the kernel does: the eight registers; the kernel's
reset and a program loaded and run after it; the mode of the two pins; the memory's switch by
the sense of the board, its two images and its contents kept across the kernel's reset; the
interrupt as the kernel enables and disables it on each kind of board, and not in a DMA mode;
TXD behind its enable; when the board needs time; DMA from the DSP in the chip's three modes;
unpacked words on a turbo board, both ways; the refusal on the other boards; DSPunpk and
DSPblock leaving a 16-bit transfer alone; 16-bit DMA to the DSP; catching up against single
microseconds; the bootstrap's end at 512 words without HF0; program memory from `$200` shared
with X and Y; a fault kept until the machine's reset.

Machine-level tests through the bus are in the root `Tests/MacXTTests` (`DSPBoardTests.swift`,
`DSPHostPortTests.swift`, `DSPCompiledLoopTests.swift`).

## Part 6 — Not modelled

- The memory expansion some machines had (more than 8K words).
- The interrupt status bit 6, which the ROM's table still calls "dsp" on the boards that are
  not turbo; NeXT's `intr.h` calls it spare and nothing was seen to use it.
- DSPblock (4.4); DSPb and DSPa as interrupt lines of a running DSP.
- Unpacked DMA on a board that is not turbo (refused).
- DMA with TREQ and RREQ both set (refused).
- The DSP's serial ports and the D-15 connector behind them.
