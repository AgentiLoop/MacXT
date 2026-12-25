# Z8530 — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTChips/Z8530/` (library product `Z8530`), a register-level
subset of the Zilog Z8530 Serial Communications Controller (SCC).
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/Z8530/SCC.swift` (MacXT HEAD 5defc07), the
package's test file, and the consumer wrapper `Sources/MacXT/SCC.swift`. Reference documents
for the implementing team: Zilog *SCC/ESCC User's Manual* (§2.3.7, Table 2-7 reset values)
and *Z8530 Technical Manual* (§7.1.10). Where the model departs from or simplifies the chip,
it is marked **[compat]**.

Notation: channel 0 = A, channel 1 = B. WRn / RRn = write / read register n. Bit 0 is least
significant.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `Z8530` and test target `Z8530Tests` of `Packages/MacXTChips/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Legacy extraction; board address decoding, clock-select storage and interrupt routing remain in MacXT. |
| `EXTRACTION.json`, `PROVENANCE.json` | 6 each | Source/extracted SHA-256 hashes. |
| `Sources/Z8530/SCC.swift` | 125 | The `SCC` value type: the register pointer, the registers behind it, the vector, the DMA request. |
| `Sources/Z8530/Channel.swift` | 65 | `Channel`: one channel, its loop, what it asks for, and its resets. Only what a guest can see again is kept (CLEANROOM_II.md, 4.2). |
| `Tests/Z8530Tests/SCCTests.swift` | 31 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public struct SCC` | One two-channel chip. |
| `public enum SCC.Unsupported: Error, CustomStringConvertible` | One case `dmaRequest`; description "Unimplemented SCC DMA request mode (WR1 bit 7)". |
| `public init()` | Zeroed registers, then hardware reset (3.3). |
| `public mutating func reset()` | Hardware reset (3.3). |
| `public var interruptRequest: Bool` | (RR3 of channel A AND $3F) ≠ 0 and WR9 bit 3 (MIE) set. |
| `public mutating func send(_ channel: Int, _ value: UInt8)` | Transmit a data byte (3.6). |
| `public var transmitRequest: Bool` | (WR1 of channel A AND $E0) = $C0 — channel A asks the DMA controller for transmit bytes. |
| `public mutating func transmitRequested(_ value: UInt8)` | A byte delivered by DMA to channel A: same as send(0, value). |
| `public mutating func dataRead(_ channel: Int) -> UInt8` | Read the data register (3.7). |
| `public mutating func controlRead(_ channel: Int) -> UInt8` | 3.5. |
| `public mutating func controlWrite(_ channel: Int, _ value: UInt8) throws` | 3.4. |

Consumer (MacXT `SCC`, not part of this package): addresses $02018000–$02019FFF with
(address AND $1FF) < 8; offset 0 = B control, 1 = A control, 2 = B data, 3 = A data, 4–7 a
clock-select byte stored by the board. Data writes call `send`. After each access the board
copies `interruptRequest` to its interrupt bit $00020000.

---

## Part 3 — Detailed behaviour (SCC.swift)

The receiver, WR1 bits 4–3 and WR2 were changed on 24 December 2026: `CLEANROOM_II.md`, the beginning of
section 4, takes precedence over 3.1 to 3.7.

### 3.1 State

Per channel: 16 read registers and 16 write registers (bytes), and one received data byte.
One register pointer shared by both channels. RR3 of channel A holds the pending-interrupt
bits of both channels; channel B's RR3 storage is never set and reads 0. WR9 of channel A is
the single master interrupt control register. WR2 of channel A supplies the vector.

Pending bits in RR3 (channel A):

| Source | Bit |
|---|---|
| A Rx | $20 |
| A Tx | $10 |
| A ext/status | $08 |
| B Rx | $04 |
| B Tx | $02 |
| B ext/status | $01 |

### 3.2 Channel reset image

For a channel, apply to write registers `new = (old AND retained) OR value`:

| WR | retained (hardware) | retained (channel) | value (hardware) | value (channel) |
|---|---|---|---|---|
| 0 | $00 | $00 | $00 | $00 |
| 1 | $24 | $24 | $00 | $00 |
| 3 | $FE | $FE | $00 | $00 |
| 4 | $FB | $FB | $04 | $04 |
| 5 | $61 | $61 | $00 | $00 |
| 10 | $00 | $60 | $00 | $00 |
| 11 | $00 | $FF | $08 | $00 |
| 14 | $C0 | $C3 | $20 | $20 |
| 15 | $00 | $00 | $F8 | $F8 |

WR2, WR6, WR7, WR8, WR9 (handled separately), WR12, WR13 are untouched. **[compat]** WR14
local loopback (bit 4) is cleared by hardware reset, following the NMOS table rather than the
later ESCC table.

Then: RR0 := (RR0 AND $B8) OR $44; RR1 := (RR1 AND $01) OR $06; RR10 := RR10 AND $40;
channel A's RR3 := RR3 AND $07 when resetting channel A, AND $38 when resetting channel B
(clears that channel's pending bits).

### 3.3 Resets

- Channel reset (from WR9 commands): apply 3.2 with the "channel" columns; then clear WR9
  bit 5 ($20).
- Hardware reset (init, `reset()`, WR9 command $C0): apply 3.2 with the "hardware" columns
  to both channels; WR9 := (WR9 AND $03) OR $C0; pointer := 0. The received data bytes are
  not cleared.

Power-up result: RR0 = $44, RR1 = $06, WR4 = $04, WR11 = $08, WR14 = $20, WR15 = $F8,
WR9 = $C0, everything else 0.

### 3.4 controlWrite(channel, value)

If the pointer is 0, the byte is a WR0 command:
- pointer := (value AND 7), plus 8 if bits 5..3 = 001 ("point high").
- If bits 5..3 = 101 ("reset Tx interrupt pending"): clear this channel's Tx pending bit.
- Other WR0 commands have no effect. WR0 itself is not stored. Return.

Otherwise: register := pointer; pointer := 0; then:
- WR1: if bit 7 (W/REQ enable) is set and NOT (channel = A and bits 7..5 = 110): throw
  `dmaRequest` (nothing stored, pointer already 0). Otherwise store WR1; no pending bit is
  cleared by the write (changed December 2026, Part 6).
- WR9 (shared): store into channel A's WR9 regardless of `channel`. Then by bits 7..6: 10 →
  channel reset A; 01 → channel reset B; 11 → hardware reset, then WR9 := value AND NOT $20
  (software reset takes MIE, status-high and DLC from the command); 00 → nothing.
- WR8 (transmit buffer): store, then send(channel, value).
- Any other register: store in this channel's write file. **[compat]** WR2 written through
  channel B goes to channel B's (unused) copy; the vector always uses channel A's WR2.

### 3.5 controlRead(channel)

Returns by pointer, then pointer := 0 in all cases:
- 0, 1, 3, 10: this channel's RR0, RR1, RR3, RR10.
- 12, 13, 15: this channel's WR12, WR13, WR15 (read-back of the written value).
- 2: interrupt vector (3.8).
- 8: dataRead(channel) (with its side effects).
- anything else: 0.

### 3.6 send(channel, value)

Transmission completes immediately. **[compat]**
1. If the channel's WR14 bit 4 (local loopback) is set: receive the byte on the same
   channel: data := value; RR0 bit 0 (Rx available) set; if WR1 bits 4..3 are not both
   clear, set the channel's Rx pending bit.
2. If WR1 bit 1 (Tx interrupt enable) is set: set the channel's Tx pending bit.

### 3.7 dataRead(channel)

Clear RR0 bit 0 and the channel's Rx pending bit; return the stored data byte.

### 3.8 Interrupt vector (RR2)

- Channel A: WR2 of channel A unmodified.
- Channel B: v := WR2 of channel A; P := channel A's RR3; "high" := WR9 bit 4.
  - If P = 0: return v OR ($60 if high else $06).
  - Else find the first set source in the order A Rx, A Tx, A status, B Rx, B Tx, B status
    and return v OR its code:

| Source | high code | low code |
|---|---|---|
| A Rx | $30 | $0C |
| A Tx | $10 | $08 |
| A status | $50 | $0A |
| B Rx | $20 | $04 |
| B Tx | $00 | $00 |
| B status | $40 | $02 |

  The code is OR-ed into WR2, not substituted for the modified bits. **[compat]**

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `loopbackInterruptAndReset` | RR0 reads $44 after power-up; with MIE, Rx interrupts and local loopback a sent byte raises the interrupt; reading it returns the byte and clears the request; reset restores RR0 $44 and no transmit request. |
| `dmaTransmitLoopback` | WR1 = $C0 on channel A gives a transmit request; a DMA-delivered byte loops back to channel A's data register. |

## Part 5 — Not modelled
Real serial timing, baud-rate generator, external lines (modem status, sync/abort), receive
from outside the chip, FIFOs, error conditions, any DMA request mode other than channel A
transmit, external/status interrupts beyond pending-bit bookkeeping.

## Part 6 — Evidence (December 2026)

A side-by-side reading against Previous's `scc.c` found one rule of this module that no manual
gives and that Previous also has, with Previous's own doubt written beside it ("FIXME: check
if this is correct"): a write of WR1 cleared the channel's pending Tx, Rx and external/status
bits whose enable bit it left clear. It was not taken from a manual: the Z8530 technical
manual (Zilog 00-2057-03, Sep 1986) names what clears an interrupt pending bit — the Reset Tx
Interrupt Pending command, reading the data register, Error Reset, Reset External/Status
Interrupts, and a channel or hardware reset — and a write of WR1 is not among them.
The write now only stores (and throws for the DMA request modes it does not model).

What the guests do with the chip was logged on the four boards (ROM Rev 2.5 v66 and Rev 3.3
v74 at the monitor and under NeXTSTEP 3.3 and OPENSTEP 4.2, 1,500 M instructions each, twelve
runs): both channels, each, WR9 = $CA (hardware reset with master enable and no vector), the
pointer commands for WR3, WR4, WR5, WR10–WR15, WR14 = $10 then $11 (baud rate generator
and local loopback), WR3 = $C1, WR5 = $EA, one byte to the data register, RR0 read ($45
afterwards: character available), the data register read, then WR9 = 2, WR0 commands $30
and $10, WR3 = $C0, WR5 = $60 and $00, WR14 = 0, 2, 3. No guest wrote WR1 or WR2, read RR1,
RR2, RR3 or RR12–RR15, or had a pending bit set at any access; none used the DMA request
mode. The reset values (`clear`), the vector's status bits (Table 4-2, status low in bits
3–1, high in bits 4–6; RR2 of channel B carries them whatever VIS says) and the pending
bit priority are the manual's. Rules the guests never reach (interrupt priority, the vector,
the DMA request) are kept as the manual gives them.
