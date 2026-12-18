# NeXTDSP — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTBoard/NeXTDSP/` (library product `NeXTDSP`): the NeXT
CPU board's side of its Motorola DSP56001, `DSPBoard`. It owns the processor and connects
it to the board: the host port window, the DSP bits of system control register 2 (SCR2),
the external memory switch, byte-wise DMA between main memory and the host port, and the
two CPU interrupt lines the DSP can drive.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: `DSPBoard.swift` as it stood in MacXTCore (MacXT HEAD 0e5636b), its
callers in `BoardRegisters.swift` and `BoardRegisterIO.swift` (same commit), the
application's `CLEANROOM_SPEC.md` (3.7; that text is now in MacXTMachine's
`CLEANROOM_SPEC.md`, same number) and the application's `DSPBoardTests` and
`DSPHostPortTests`. Only the 68040 boards are covered: what the application's 3.7 says of a
68030 board is no longer in the code and is not specified here.
Manuals, and what is not in them:

| Subject | Source |
|---|---|
| The processor, its host interface registers (ICR, CVR, ISR, IVR, RX/TX bytes), HREQ, the DMA modes and the DMA address counter | Motorola DSP56000/DSP56001 Digital Signal Processor User's Manual (1990), section 10 (10.2.3.2.6 for the counter). The processor is the external package `DSP` (`../../../DSP`), with its own `CLEANROOM_SPEC.md`. |
| The DSP's external memory and its images | NeXT General Reference, Appendix E, "Details of the DSP". |
| The host port's address, the DSP's two interrupt bits | NetBSD `sys/arch/next68k/include/cpu.h` (`NEXT_P_DSP`, `NEXT_I_DSP_3`, `NEXT_I_DSP_4`). |
| What the SCR2 bits do (3.2, 3.3), where the interrupts are routed and behind which enables (3.4), how DMA bytes map onto host registers and memory (3.6) | In none of them. Fitted to what the NeXT ROMs, NeXTSTEP 3.3 and OPENSTEP 4.2 do; marked **[compat]**; pinned by tests because no document can be cited. |
| The DSP's clock and DMA rate following the board clock (3.5) | MacXT's own, not NeXT's; marked **[compat]**. |

Notation: `$` = hexadecimal. `interrupts` is the board's interrupt-status word. HREQ = the
DSP's host request with the host interface in interrupt mode (host mode 0); TXD = the DSP's
transmit line (`DSP56K.transmitInterrupt`); a DMA request = the host request in a DMA mode
(host mode 1–3).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTDSP` and test target `NeXTDSPTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). Depends on `DSP` (external package), `EmulatorAudio` (package `MacXTHost`) and `NeXTDMA` (this package). |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Where the code came from. |
| `PROVENANCE.json` | 7 | The file it was taken from and its SHA-256. |
| `Sources/NeXTDSP/DSPBoard.swift` | 145 | The `DSPBoard` value type. |
| `Tests/NeXTDSPTests/DSPBoardTests.swift` | 207 | Swift Testing; see Part 4. |

Used from other modules: `DSP56K` (`init(externalWords:)`, `readHI`, `writeHI(_:register:)`,
`launch(chipMode:)`, `hardReset()`, `tick(clocks:)`, `latchInterrupt`, `vecLineB`,
`memoryEnabled`, `isRunning`, `parked`, `hostInterruptPending`, `dmaPending`,
`transmitInterrupt`, `hostMode`, `requestEnables`, `dmaBytesLeft`); `ATCFrameCounts`
(`restart()`, `pass(_:sixteenBitWords:)`); `DMAController` (`dspReady`,
`dspByte(_:toMemory:ram:interrupts:)`).

---

## Part 2 — Public interface (must match exactly)

`public struct DSPBoard`

| Member | Behaviour |
|---|---|
| `public private(set) var dsp: DSP56K` | The processor, with 32,768 words of external memory. |
| `public var atcFrameCounts: ATCFrameCounts` | The ATC sound filter that DMA bytes going to the DSP pass through (EmulatorAudio). |
| `public init(turbo: Bool, clockMHz: Int)` | 3.1. |
| `public static func hostRegister(_ address: UInt32) -> Int` | address AND 7. Usable from inlined code in other modules. |
| `public mutating func readHostPort(_ address: UInt32) -> UInt8` | The DSP's host register `hostRegister(address)`, read. |
| `public mutating func writeHostPort(_ value: UInt8, address: UInt32)` | The same register, written. |
| `public mutating func writeControl(_ value: UInt8)` | 3.2. |
| `public mutating func memoryEnable(scr2Byte3: UInt8)` | 3.3. |
| `public mutating func reset(scr2Byte3: UInt8)` | 3.2. |
| `public func cpuInterrupts(scr2: [UInt8], bmapEnables: UInt8) -> (level3: Bool, level4: Bool)` | 3.4. `scr2` is the four bytes of SCR2, most significant first. |
| `public func isActive(dmaReady: Bool) -> Bool` | 3.5. Usable from inlined code. |
| `public mutating func microsecond(dma: inout DMAController, ram: inout [UInt8], interrupts: inout UInt32)` | 3.5, 3.6. |

---

## Part 3 — Detailed behaviour

### 3.1 Construction
`turbo` selects the turbo boards' variants below. `clockMHz` is the board clock the machine
runs (3.5). The DSP is made with 32,768 external words and is in reset; the stored control
byte is 0; the ATC filter is fresh. The memory switch is not set by `init`: the consumer
calls `memoryEnable` with SCR2's reset value.

The host port's eight registers are the DSP's host interface registers 0–7 in the manual's
order (ICR, CVR, ISR, IVR, unused, and the high, middle and low data bytes). At reset they
read $00, $12, $06, $0F, 0, 0, 0, 0.

### 3.2 SCR2 byte 0: `writeControl(value)` **[compat]**

| Bit | Meaning |
|---|---|
| $80 | run: clear holds the DSP in reset |
| $40 | raise IRQB in the DSP when a DMA block ends (3.6) |
| $20 | unpacked DMA (3.6) |
| $10, $08 | the mode pins MODB, MODA, inverted |

The value is stored whole. If bit $80 did not change, nothing else happens. If it changed,
the ATC filter restarts, and:
- rising: the DSP leaves reset in operating mode (NOT (value >> 3)) AND 3. (So $90 starts
  mode 1, the bootstrap from the host port; $98 mode 0; $88 mode 2; $80 mode 3.)
- falling: the DSP is reset.

`reset(scr2Byte3)`: stored control := 0, the DSP is reset, the ATC filter restarts, then
`memoryEnable(scr2Byte3)`.

### 3.3 The external memory switch: `memoryEnable(scr2Byte3)` **[compat]**
External memory is wanted when (bit $20 of SCR2 byte 3 is set) = `turbo`: set enables it on
a turbo board, clear enables it on the other 68040 boards. If that differs from the DSP's
`memoryEnabled`, it is set; switching it on always gives fresh zeroed memory, so the call
changes nothing when the state already matches.

### 3.4 CPU interrupts: `cpuInterrupts(scr2, bmapEnables)` **[compat]**
`bmapEnables` is byte $0C of the board's BMAP registers.

- Turbo boards: (level3 false, level4 = HREQ OR (TXD AND bit $80 of SCR2 byte 1)).
- Other boards, bit $40 of SCR2 byte 3 clear: (level3 = HREQ, level4 false). TXD is not
  routed.
- Other boards, that bit set: (level3 false, level4 = (HREQ AND bit $20 of `bmapEnables`)
  OR (TXD AND bit $10 of `bmapEnables`)).

A request in a DMA mode is not HREQ and reaches neither line.

### 3.5 Time
The real DSP56001 ran at 25 MHz, for which this model moves at most 8 DMA bytes a
microsecond. MacXT runs its boards at 50 or 66 MHz and raises both by the same factor:
clocks per microsecond = `clockMHz`; DMA bytes per microsecond = ⌊8 × `clockMHz` / 25⌋ (16
at 50 MHz, 21 at 66 MHz). **[compat]**

`isActive(dmaReady)` = (the DSP is running AND is not parked) OR (the DSP has a DMA request
AND `dmaReady`), where `dmaReady` is the DMA controller's `dspReady`. A program parked on a
wait for the host needs no time until the host comes. The consumer calls `microsecond` only
while this holds.

`microsecond(dma, ram, interrupts)`: the DSP runs `clockMHz` clocks; then the DMA bytes of
3.6.

### 3.6 DMA between memory and the host port **[compat]**
Up to the microsecond's quota of bytes, one at a time, for as long as the DSP has a DMA
request and `dma.dspReady` holds:

1. If the DSP's DMA byte counter (`dmaBytesLeft`) is 0, a word begins: the counter := 4 on a
   turbo board with unpacked DMA, otherwise 4 − host mode (3 bytes in the 24-bit mode 1, 2
   in the 16-bit mode 2, 1 in the 8-bit mode 3).
2. The counter is decremented and one byte moves through host register 7 − counter. (So
   packed 24-bit words use registers 5, 6, 7: high byte first.)
3. On the other boards with unpacked DMA, when the counter has reached 0, one more byte
   moves through register 4, the unused one: it reads 0 and ignores writes. This padding
   byte does not count against the microsecond's quota.
4. If any byte of this step ended the DMA block and control bit $40 is set, IRQB is latched
   in the DSP.

One byte "moves" in the direction the DSP's request enables say: to the DSP when they equal 2
(TREQ), otherwise from the DSP.
- From the DSP: the host register is read and the byte is stored at the DMA channel's
  address (`dspByte(byte, toMemory: true)`).
- To the DSP: the byte at the channel's address is fetched, passes the ATC filter (as part
  of a 16-bit word stream when host mode is 2 and DMA is packed) and is written to the host
  register.

Resulting layouts for the 24-bit word $123456: packed, `12 34 56` on every board; unpacked
on a turbo board `00 12 34 56`; unpacked on the other boards `12 34 56 00`. A byte that
finds the channel not ready moves nothing.

### 3.7 How the machine uses it (MacXT `BoardRegisters`, `BoardRegisterIO`)
- Device addresses $02008000–$02009FFF are the host port (the eight registers repeat every
  8 bytes); after each access the board recomputes the DSP's interrupt bits.
- A write to SCR2 byte 0 calls `writeControl`, to byte 3 `memoryEnable`; SCR2 bytes 0, 1
  (turbo) and 3 and BMAP byte $0C recompute the interrupt bits.
- The interrupt bits: level3 → bit $00000040 of the interrupt status, level4 → bit
  $00004000, each set or cleared to match `cpuInterrupts`.
- Device time: while `isActive(dmaReady: dma.dspReady)` the board advances a microsecond at
  a time and calls `microsecond`, then recomputes the interrupt bits.
- The board is made with `clockMHz` = the machine's board clock (50, or 66 on turbo boards),
  and the board's reset calls `reset` with SCR2's reset value.

---

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `hostPortIsTheEightHostRegistersWhereverInTheWindow` | `hostRegister`; the eight reset values; a write through one image of the block read through another. |
| `runBitStartsTheDSPInTheModeOfTheInvertedPins` | $98, $90, $88, $80 start modes 0, 1, 2, 3; mode 1 waits for the host; the other bits do not restart it; clearing the run bit resets. |
| `memorySwitchHasOppositeSenses` | Bit $20 of SCR2 byte 3 enables external memory on a turbo board and disables it on the others; `reset` applies it. |
| `hostRequestReachesLevel3OrLevel4` | The three routing cases of 3.4 for HREQ with and without the enables; a DMA request reaches neither level. |
| `transmitPinReachesLevel4BehindItsEnable` | TXD: level 4 behind SCR2 byte 1 bit $80 (turbo) or BMAP bit $10 with SCR2 byte 3 bit $40 (others); not routed without them; cleared by a reset. |
| `boardNeedsTimeOnlyWhileTheDSPWorksOrItsDMAChannelCanMove` | `isActive`: false in reset, true while running, false once parked, true again after a host word, and for a DMA request only with a ready channel; the echo program's answer. |
| `dmaFromTheDSPLaysWordsOutByBoardAndPacking` | The three layouts of 3.6 for two words on both kinds of board, bytes on either side untouched, block completion. |
| `dmaToTheDSPFeedsTheTransmitBytes` | Three bytes of memory reach the DSP as one word, high byte first; memory unchanged. |

Through the machine's bus: the application's `DSPBoardTests` (IRQB at block end, the memory
switch, parking) and `DSPHostPortTests` (reset values, the mirror, interrupts, DMA to memory,
the unpacked layouts).

## Part 5 — Not modelled
The 68030 board's variants, the DSP's serial ports beyond the TXD line, DMA requests while
the channel is not ready (nothing moves, nothing is lost), and DMA timing finer than a
microsecond.
