# Z8530 — Clean Room II specification

| | |
|---|---|
| Module | `Z8530` (target in `Packages/MacXTChips/Package.swift`, sources in `Serial/Sources/Z8530/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document and the public Zilog Z8530 SCC documentation. Where the two
   disagree, this document wins. Do not open the module's current sources, its git history
   or Clean Room I.
2. Only section 3 is fixed word for word. Storage, helpers, file layout and internal names
   are yours; do not try to reconstruct the earlier layout.
3. Section 6 is the acceptance test, together with the package tests (including the
   performance test), a differential run against the checkpoint build and the five
   headless boots.
4. **[compat]** marks emulator policy or simplification. Reproduce it.

## 2. What the device is

The Zilog Z8530 Serial Communications Controller has two serial channels, A and B. On NeXT
machines it drives the two serial ports on the back. Software reaches each channel through
a control port (an indirect register file: write a register number, then read or write the
register) and a data port. MacXT connects nothing to the ports. What matters is that the
chip comes out of reset correctly, that its interrupt bookkeeping and vector match the real
chip closely enough for NeXTSTEP's serial driver, and that internal loopback works, which
the ROM uses for its self-test.

## 3. Public interface (fixed)

```swift
public struct SCC {
    public enum Unsupported: Error, CustomStringConvertible {
        case dmaRequest
        public var description: String   // "Unimplemented SCC DMA request mode (WR1 bit 7)"
    }
    public init()
    public mutating func reset()
    public var interruptRequest: Bool { get }
    public mutating func send(_ channel: Int, _ value: UInt8)
    public var transmitRequest: Bool { get }
    public mutating func transmitRequested(_ value: UInt8)
    public mutating func dataRead(_ channel: Int) -> UInt8
    public mutating func controlRead(_ channel: Int) -> UInt8
    public mutating func controlWrite(_ channel: Int, _ value: UInt8) throws
}
```

`channel` is 0 for A and 1 for B (any value other than 0 means B).

## 4. Programming model

**Changed 24 December 2026** after MacXT2's SerialCommunicationsController and Zilog's manual; where the
sections below say otherwise, this holds:

- WR2 is one register, written through either channel (the manual: "The SCC contains only one WR2").
- WR3 bit 0 enables the receiver. A looped-back byte is received only then. Both resets clear it.
- Received characters wait in order, three at most (the manual's "three deep 8-bit Data FIFO"); one more
  is lost, and the overrun is not reported. RR0 bit 0 is set while any waits. A read of the data
  register takes the oldest, or gives 0 with none there. Both resets empty the queue.
- WR1 bits 4–3: 00 no receive interrupt; 01 on the first character, then none until WR0's command 100
  ("enable interrupt on next Rx character") or a reset; 10 on every character, pending until the last
  is taken; 11 on special conditions only, which do not arise here.
- WR0's command 010 clears the external/status pending bit, which nothing here sets.
- Not modelled: a character that already waits when WR1 is written does not interrupt.

The one shared rule kept is the order receive before transmit when a byte is sent in loopback, which
no guest can tell: both pending bits are set by the same write.

Register names follow Zilog: WRn are write registers, RRn read registers.

### 4.1 State

- For each channel: write registers WR0–WR15 and read registers RR0–RR15 (bytes), and the
  last received byte.
- One register pointer shared by both channels.
- RR3 exists only once, on channel A, and holds the interrupt-pending bits of both
  channels; RR3 read through channel B is 0.
- WR9 (master interrupt control) exists only once; writes through either channel reach it.
- The interrupt vector base is channel A's WR2.

Interrupt-pending bits (RR3 of A):

| Source | A | B |
|---|---|---|
| receive | $20 | $04 |
| transmit | $10 | $02 |
| external/status | $08 | $01 |

### 4.2 Reset images

A reset changes a channel's write registers bit-wise: each listed register keeps the bits in
"kept" and then has the bits in "set" turned on. Registers not listed (WR2, WR6, WR7, WR8,
WR12, WR13; WR9 is handled separately) are left alone.

| Register | kept (hardware reset) | set (hardware reset) | kept (channel reset) | set (channel reset) |
|---|---|---|---|---|
| WR0 | none | — | none | — |
| WR1 | $24 | — | $24 | — |
| WR3 | $FE | — | $FE | — |
| WR4 | $FB | $04 | $FB | $04 |
| WR5 | $61 | — | $61 | — |
| WR10 | none | — | $60 | — |
| WR11 | none | $08 | all | — |
| WR14 | $C0 | $20 | $C3 | $20 |
| WR15 | none | $F8 | none | $F8 |

**[compat]** A hardware reset clears WR14's local-loopback bit (bit 4), following the
original NMOS part rather than the later ESCC tables.

Either kind of reset also sets, for that channel: RR0 keeps bits $B8 and gains $44 (Tx buffer
empty, Tx underrun); RR1 keeps bit $01 and gains $06; RR10 keeps only bit $40; and that
channel's three pending bits are cleared from RR3. The received byte is never cleared.

- **Channel reset** (WR9 commands, 4.4): the image above for that one channel; then WR9 bit
  5 ($20) is cleared.
- **Hardware reset** (`init`, `reset()`, WR9 command): the hardware image for both channels;
  WR9 keeps bits 1–0 and gets $C0; the register pointer becomes 0.

**What can be seen of this.** A guest reads back WR12, WR13 and WR15, and only WR1, WR2, WR9 and
bit 4 of WR14 change what the chip does. RR0 is $44 with bit 0, RR1 always $06 and RR10 always 0.
An implementation need keep nothing else: writes to the other registers are taken and forgotten,
and a reset clears WR1, the loopback bit, the pending bits and RR0 bit 0, sets WR15 to $F8 and
leaves WR2, WR12, WR13 and the received byte.

Starting from all zeros, `init()` therefore leaves: RR0 $44, RR1 $06 on both channels; WR4
$04, WR11 $08, WR14 $20, WR15 $F8 on both; WR9 $C0; everything else 0.

### 4.3 Interrupt and DMA outputs

- `interruptRequest` is true when any of RR3's six pending bits is set and WR9's master
  interrupt enable (bit 3) is set.
- `transmitRequest` is true when channel A's WR1 bits 7–5 are 110 (wait/request enabled,
  request function, on transmit): channel A wants the DMA controller to feed it bytes.
  `transmitRequested(v)` is how the DMA controller delivers one; it behaves exactly like
  `send(0, v)`.

### 4.4 Control port writes

With the pointer at 0 a control write is a WR0 command:
- The new pointer is the low three bits of the value, plus 8 when bits 5–3 are 001
  ("point high").
- Bits 5–3 = 101 ("reset Tx interrupt pending") clears this channel's transmit-pending bit.
- No other WR0 command does anything, and WR0 itself is not stored.

With the pointer not 0 the write goes to the register it selects, and the pointer returns
to 0 (before any error below):
- **WR1**: if bit 7 (wait/request enable) is set, the only accepted setting is channel A
  with bits 7–5 = 110; anything else throws `Unsupported.dmaRequest` and stores nothing.
  Otherwise WR1 is stored and no pending bit changes (see CLEANROOM_SPEC.md Part 6).
- **WR9** (shared): stored. Then its top two bits are a command: 10 resets channel A, 01
  resets channel B (channel resets), 11 performs a hardware reset after which WR9 becomes the
  written value without bit 5 (so a software reset takes master enable, status-high and
  the low bits from the command), 00 does nothing.
- **WR8** (transmit buffer): stored, then the byte is sent as by `send`.
- Any other register: stored in this channel's write file. **[compat]** That includes WR2
  written through channel B, which goes to a copy no one uses; the vector always comes from
  channel A's WR2.

### 4.5 Control port reads

The register selected by the pointer is returned and the pointer goes back to 0:

| Pointer | Returns |
|---|---|
| 0, 1, 10 | this channel's RR0, RR1, RR10 |
| 3 | RR3 on channel A; 0 on channel B |
| 12, 13, 15 | this channel's WR12, WR13, WR15 (the values last written) |
| 2 | interrupt vector (4.7) |
| 8 | the received byte, as `dataRead` (with its side effects) |
| anything else | 0 |

### 4.6 Data

`send(channel, value)` — transmission finishes at once. **[compat]**
1. If the channel is in local loopback (WR14 bit 4), the byte is received on the same
   channel: it becomes the received byte, RR0 bit 0 (Rx character available) is set, and if
   receive interrupts are enabled (WR1 bits 4–3 not both 0) the channel's receive-pending bit
   is set.
2. If Tx interrupt enable (WR1 bit 1) is set, the channel's transmit-pending bit is set.

`dataRead(channel)` clears RR0 bit 0 and the channel's receive-pending bit and returns the
received byte (the same byte again if read twice).

### 4.7 Interrupt vector (RR2)

- Read through channel A: channel A's WR2, unmodified.
- Read through channel B: channel A's WR2 OR-ed with a code for the highest-priority pending
  source. Priority from highest: A receive, A transmit, A external/status, B receive,
  B transmit, B external/status. The code depends on WR9 bit 4 (status high):

| Highest pending | code, status high | code, status low |
|---|---|---|
| A receive | $30 | $0C |
| A transmit | $10 | $08 |
| A ext/status | $50 | $0A |
| B receive | $20 | $04 |
| B transmit | $00 | $00 |
| B ext/status | $40 | $02 |
| nothing pending | $60 | $06 |

**[compat]** The code is OR-ed into WR2 rather than replacing the vector bits, so a WR2 with
those bits already set keeps them.

## 5. How MacXT uses it

The board maps the chip at $02018000–$02019FFF for addresses with `(address & $1FF) < 8`:
offset 0 channel B control, 1 channel A control, 2 channel B data, 3 channel A data;
offsets 4–7 are a clock-select byte the board keeps itself. Data writes call `send`.
After every access the board copies `interruptRequest` into its interrupt bit $00020000.
The DMA controller polls `transmitRequest` and feeds bytes with `transmitRequested`. A thrown
`dmaRequest` stops the machine with its description. Board reset calls `reset()`.

## 6. Test vectors

`cw(ch, v)` = `controlWrite`, `cr(ch)` = `controlRead`. "WRn ← v on ch" means cw(ch, n) then
cw(ch, v) (for n ≥ 8: cw(ch, $08 | n−8) then cw(ch, v)).

| # | Steps | Expected |
|---|---|---|
| 1 | fresh: cr(0) (RR0 A), cr(1) (RR0 B) | $44, $44 |
| 2 | fresh: cw(0,1) cr(0) | $06 |
| 3 | fresh: cw(0,$0F) cr(0) (WR15 read-back) | $F8 |
| 4 | fresh: `interruptRequest`, `transmitRequest` | false, false |
| 5 | WR14 ← $10 on A; WR1 ← $12 on A; WR9 ← $08; `send(0,$5A)` | `interruptRequest` true; RR3 A = $30; RR0 A bit 0 set |
| 6 | after 5: `dataRead(0)`; RR3 A | $5A; $10 |
| 7 | after 6: cw(0,$28) (reset Tx int pending); RR3 A | $00; `interruptRequest` false |
| 8 | WR2 ← $40 on A; with nothing pending: vector via B (cw(1,2) cr(1)) | $46 |
| 9 | after 8, WR9 ← $10 (status high); vector via B | $60 |
| 10 | after 9, WR14 ← $10 and WR1 ← $10 on B, `send(1,1)`; vector via B; RR3 A | $60 ($40 OR B-receive code $20); $04 |
| 11 | fresh; WR14 ← $10, WR1 ← $10 on A; `send(0,1)`; vector via B; via A | $0C; $00 |
| 12 | cw(0,1) cw(0,$80) | throws `dmaRequest`; next cw(0,x) is a WR0 command again |
| 13 | WR1 ← $C0 on A | no throw; `transmitRequest` true |
| 14 | after 13: `transmitRequested(9)` with A in loopback | A received byte 9 |
| 15 | WR1 ← $C0 on B | throws `dmaRequest` |
| 16 | WR14 ← $10 on A; WR9 ← $C9 (hardware reset command) | RR0 A $44; `interruptRequest` false (nothing pending although master enable is on); then WR1 ← $12 on A and `send(0,3)` gives RR3 $10 only (loopback was cleared) |
| 17 | A loopback with WR1 $12, `send(0,3)`; WR1 ← $02 on B, `send(1,3)`: RR3 = $32; then WR9 ← $80 | RR3 = $02 (A's bits cleared, B's kept) |
| 18 | cw(1,3) cr(1) with pending bits set | 0 (RR3 via B) |
| 19 | cw(0,4) cr(0) (pointer 4, not readable) | 0, pointer back to 0 |

## 7. Not modelled

Real serial lines, baud-rate generation and timing, synchronous modes, modem-control
signals and their external/status interrupts, receive DMA, FIFOs, error conditions.
