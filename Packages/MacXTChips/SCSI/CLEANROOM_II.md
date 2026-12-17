# NCR53C90SCSI — Clean Room II specification

| | |
|---|---|
| Module | `NCR53C90SCSI` (target in `Packages/MacXTChips/Package.swift`, sources in `SCSI/Sources/NCR53C90SCSI/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the hardware facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word. How state is stored, what private helpers exist,
   how the file is organised, and what things are called inside it are yours to choose.
   Do not try to guess the earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests, a differential run
   against the checkpoint build and the five headless boots must all agree.
4. Items marked **[compat]** are emulator policy, not documented hardware. Reproduce them.

## 2. What the device is

The NCR 53C90 ("ESP", Enhanced SCSI Processor) and its 53C90A revision are single-chip SCSI
bus controllers. The CPU loads a 16-byte FIFO, writes a command, and the chip runs a whole bus
sequence on its own (arbitration, selection, sending the CDB from the FIFO) and then
interrupts. Data phases go either through the FIFO a byte at a time or through a DMA port
under a 16-bit transfer counter. Status and message bytes are collected with one more
command, and a final "message accepted" lets the target leave the bus. The command register
is two deep: a second command may be written while the first is still running.

On the NeXT CPU board the chip sits at $02014000 and acts as initiator (normally SCSI ID 7).
Next to it the board has a DMA control byte ($02014020) and a DMA status byte ($02014021)
that steer the board's SCSI DMA channel.

In the emulator the SCSI bus does not exist as signals. Targets are `SCSITargetKit.SCSITarget`
values owned by the chip, one per ID; selecting a target runs its `execute` at once, and the
chip then walks the initiator through the resulting phases. The board's DMA engine pulls and
pushes data through a handful of methods (section 4.8). Time only matters for the selection
timeout, which the host counts down in microseconds.

## 3. Public interface (fixed)

```swift
import Foundation
import SCSITargetKit

public struct ESP {
    public struct BusError: Error {
        public let address: UInt32
        public let write: Bool
    }
    public enum Unsupported: Error, CustomStringConvertible {
        case command(UInt8)
        case identify(UInt8)
        public var description: String
    }

    public static let interrupt: UInt32 = 0x0000_1000
    public static func register(_ address: UInt32) -> UInt32?

    public init(is53C90A: Bool, targets: [Int: SCSITarget] = [:])
    public subscript(target id: Int) -> SCSITarget? { get set }
    public mutating func reset(interrupts: inout UInt32)
    public mutating func readByte(at address: UInt32, interrupts: inout UInt32) throws -> UInt8
    public mutating func writeByte(_ value: UInt8, at address: UInt32, interrupts: inout UInt32) throws

    public var selectionRemaining: Int { get }
    public mutating func advanceMicrosecond(interrupts: inout UInt32)
    public mutating func pass(quietMicroseconds count: Int)

    public var dmaIdle: Bool { get }
    public var dmaWrites: Bool { get }
    public mutating func takeDMAFlush() -> Bool
    public mutating func dmaByte() -> UInt8?
    public mutating func dmaWritePrologue() -> Bool
    public mutating func dmaAccept(_ byte: UInt8) -> Bool
    public mutating func dmaServiceComplete(filledBurst: Bool, interrupts: inout UInt32)
}
```

`description` texts: `command(c)` → `Unimplemented ESP command $` + `c` in uppercase hex
without leading zeros (`$C1`, `$40`); `identify(m)` → `Unimplemented ESP message $` + `m` the
same way (`$A0`, `$0`). `BusError` has no public initializer.

`interrupts` is the board's interrupt-status word. The chip only sets or clears `interrupt`;
all other bits come back unchanged.

## 4. Programming model

Throughout: **INT** is the chip's interrupt-pending flag (status bit 7). The board **line**
(`interrupt` in `interrupts`) is set only while INT is set *and* DMA control bit 5 (interrupt
enable) is set. **Connected** means a selection succeeded and the target has not yet been
released by "message accepted" or a reset.

### 4.1 Address decoding

`register(address)` is nil outside $02014000…$02015FFF. Inside, the address is reduced by
keeping only its bits 8, 5 and 0–3 (mask $12F); the result is the register number if it is
$00–$0F, $20 or $21, otherwise nil. So bit 8 set always gives nil, and bits 4, 6, 7, 9–12
are don't-care (aliases).

`readByte`/`writeByte` on an address that does not decode throw
`BusError(address, write: false/true)`.

### 4.2 Registers

| Reg | Read | Write |
|---|---|---|
| $00 | transfer counter bits 0–7 | count latch low byte |
| $01 | transfer counter bits 8–15 | count latch high byte |
| $02 | FIFO (4.7) | FIFO: append; when already holding 16 bytes, the 16th byte is overwritten and gross error is set |
| $03 | command register readback (4.3) | command (4.3) |
| $04 | status: INT ($80), gross error ($40), terminal count ($10), and the bus phase in bits 0–2 | destination bus ID (low 3 bits used) |
| $05 | interrupt status; see acknowledge below | selection timeout value |
| $06 | sequence step | synchronous period (stored, no effect) |
| $07 | number of bytes in the FIFO | synchronous offset (stored, no effect) |
| $08 | configuration | configuration (bits 0–2 = own ID; bit 6 = no interrupt on bus reset) |
| $09 | last byte written here | clock conversion factor |
| $0A | last byte written here | test (stored, no effect) |
| $0B | 53C90A: last byte written here; 53C90: always 0 | configuration 2 (stored) |
| $0C–$0F | $01 **[compat]** | ignored |
| $20 | DMA control | DMA control (4.8) |
| $21 | DMA status | DMA status |

Writing the count latch does not change the counter; only a command with the DMA bit (bit 7)
copies the latch into the counter, a latch of 0 meaning 65 536 (which then reads back as
$00 $00). Terminal count is cleared at that moment.

Bus phases reported: 0 = data out (also used for bus free), 1 = data in, 3 = status,
7 = message in.

**Acknowledge.** Reading $05 returns the interrupt status. If INT is set, the read also
clears the interrupt status to 0, clears gross error (and the other error bits $28, never
set), clears INT and the line, and ends the busy command (4.3) — which can start a waiting
command and therefore throw from `readByte`. If INT is clear, the read has no side effects
(it may return a cause that has not been signalled yet). The sequence step is not cleared.

Interrupt status values used: $08 function complete, $10 bus service, $18 both (selection
done), $20 disconnect, $40 illegal command (OR-ed into whatever is there), $80 bus reset.

Gross error is set by: FIFO overflow on write; writing a command while one is already
waiting; a FIFO-mode transfer-information when the FIFO is full. It is cleared only by an
acknowledge or a chip reset.

### 4.3 Command register

A command is **busy** from the moment it starts until either it ends by itself (the commands
marked "ends at once" in 4.4) or, for commands that interrupt, until the interrupt is
acknowledged. Raising INT when it is already set changes nothing.

Writing a command byte C (after the sticky-reset rule below):
- C with low seven bits $02 (chip reset) or $03 (bus reset) runs immediately, busy or not.
- Otherwise, if nothing is busy, C starts now. If something is busy, C waits; there is one
  waiting place, and writing again while a command waits replaces it and sets gross error.
- A waiting command starts as soon as the busy one ends.

**Sticky chip reset [compat].** After a chip reset has been written to the command register,
it stays latched: every following command write whose low seven bits are not 0 is discarded
and the chip reset runs again instead. Writing a NOP ($00 or $80) clears the latch (and runs
the NOP; $80 loads the counter as usual). A chip reset caused any other way (DMA control
bit 1, `reset`, `init`) does not latch.

**Readback ($03).** Reads the command that last started through the normal path. It becomes
0, and any waiting command is thrown away (unless a chip reset is latched), whenever: a
selection finishes (either way), an illegal command is reported, a transfer stops with count
left over, or a reset happens. Chip and bus resets themselves do not appear in the readback.

**Acceptance.** Command bits 4–6 give its group. Group 0 (bits 4–6 clear) is always allowed.
While disconnected only group $40 (selection) is allowed; while connected only group $10
(initiator). Anything else is an **illegal command**: the readback clears, interrupt status
gets $40 OR-ed in, INT is raised; the counter is not loaded. For allowed groups the DMA bit
loads the counter (4.2) before the command is examined further, even if the command then
turns out to be illegal or unsupported.

### 4.4 Commands

| Code (low 7 bits) | Name | Behaviour |
|---|---|---|
| $00 | NOP | ends at once |
| $01 | flush FIFO | empties the FIFO; ends at once |
| $02 | chip reset | 4.9 |
| $03 | bus reset | every target's `reset()`; bus-side reset (4.9); if configuration bit 6 is clear: phase 0, interrupt status $80, INT; if set: ends at once |
| $41 / $42 | select without / with ATN | 4.5 |
| $10 | transfer information | 4.6 |
| $18 | transfer pad | 4.6 |
| $11 | initiator command complete | DMA bit → throws `command`. Requires phase 3 and at most 14 bytes in the FIFO, else illegal. Appends the reply's status byte and message byte (0) to the FIFO; phase 7; interrupt status $08; INT |
| $12 | message accepted | requires phase 7, else illegal. Releases the target (disconnected, reply dropped, nothing expected), phase 0, interrupt status $20; INT |
| $44 | enable selection | ends at once |
| $40, $43, $45 | — | throw `command(C)` (C including its DMA bit) |
| other codes in an allowed group | — | illegal command |

A thrown `Unsupported` leaves the command busy.

### 4.5 Selection ($41, $42)

The sequence step becomes 0. Let id = destination bus ID & 7.

**Nobody answers** — no target installed at id, or id equals the own ID in configuration
bits 0–2 (note: with the reset configuration of own ID 0, a target at ID 0 cannot be selected
**[compat]**):
- phase 3, interrupt status $20 (assigned, not raised yet), readback cleared;
- the selection timeout starts at ⌊selection timeout value × 8192 × clock conversion ÷ 20⌋
  microseconds (a fixed 20 MHz clock **[compat]**). If that is 0, INT is raised now;
  otherwise when the timer runs out (4.10). The command stays busy until acknowledged.

**A target answers:**
- with the DMA bit set → throw `command(C)` (only now, after the target was found);
- the CDB is the whole FIFO content. For $42 the first FIFO byte is an IDENTIFY message
  (0 if the FIFO is empty): it must have bit 7 set and bits 3–5 clear (bit 6 is allowed),
  otherwise throw `identify(byte)`; it is removed from the CDB, and if more than one CDB byte
  remains, CDB byte 1's top three bits are replaced by the IDENTIFY's low three bits (LUN);
- the FIFO is emptied; the target executes the CDB (its new state is kept in its slot);
- the chip is now connected to that ID; the number of data-out bytes expected is the reply's
  `dataOut`; phase = 0 if that is non-zero, else 3 if the reply has no data, else 1;
- sequence step 4, interrupt status $18, readback cleared, INT.

### 4.6 Data phases

**Transfer information ($10)**
- If connected, in phase 0 and data-out bytes are expected: requires the DMA bit (FIFO-mode
  data out is not supported: throw `command(C)`). Starts a DMA-out transfer. No interrupt yet.
- Otherwise requires phase 1 with reply bytes left, else illegal.
- With the DMA bit: starts a DMA-in transfer and marks the FIFO for draining. No interrupt
  yet.
- Without: if the FIFO holds 16 bytes, set gross error and report illegal. Otherwise move the
  next reply byte into the FIFO (phase becomes 3 after the last), interrupt status $10, INT.
  The counter is not used.

**Transfer pad ($18)** — requires connected and either phase 1, or phase 0 with data-out
expected; else illegal. Data out: while in phase 0 and the counter is non-zero, decrement it
and give the target a zero byte (4.8, device input). Data in: skip min(counter, bytes left)
reply bytes, decrement the counter by as many; phase 3 if none are left. Then: counter 0 →
terminal count; otherwise readback cleared. Interrupt status $10, INT. (The counter is
whatever it is; it is only reloaded if the pad command has the DMA bit.)

### 4.7 Reading the FIFO ($02)

- FIFO not empty: return the oldest byte. If that empties it and no transfer is active, the
  drain mark is cleared.
- FIFO empty, DMA control bit 4 (board DMA mode) clear, and a device byte is available
  (4.8): take it, then perform the service step of `dmaServiceComplete(filledBurst: false)`,
  and return the byte.
- Otherwise 0.

### 4.8 Working with the board DMA

**DMA control write ($20)**: the byte is stored; bit 2 marks a flush request; bit 1 performs
a chip reset (4.9 — which also drops a flush request made by the same write); then the line
is cleared if bit 5 is clear, or set if bit 5 is set and INT is set. Bit 4 selects board DMA
mode (bytes go between the chip and memory through the methods below) versus FIFO mode (the
CPU reads data bytes from the FIFO).

A **device byte is available** while a transfer is active, the counter is non-zero, the phase
is 1 and reply bytes remain. Taking one decrements the counter, advances through the reply,
and switches to phase 3 after the last byte.

**Device input** (a data-out byte reaching the target): bytes are collected into blocks of
the selected target's block size (learned at selection, or when the subscript replaces the
selected ID's target). Each byte decrements the expected count. When a block is complete it
is handed to the target's `write`; if that fails, the reply status becomes 2 (CHECK
CONDITION) and nothing more is expected. When nothing more is expected the phase becomes 3.
If the selected slot has no target (block size unknown) the first byte already sets reply
status 2, clears the expected count and goes to phase 3.

| Member | Behaviour |
|---|---|
| `dmaIdle` | true when no transfer is active, the FIFO is not marked for draining and no flush is requested |
| `dmaWrites` | true while a DMA-out transfer is active |
| `takeDMAFlush()` | returns whether a flush was requested and clears the request |
| `dmaByte()` | nil unless board DMA mode is on. If the FIFO is marked for draining and holds bytes, returns the oldest (unmarking when that empties it and no transfer is active). Otherwise returns a device byte if available, else nil |
| `dmaWritePrologue()` | while the FIFO has bytes, the counter is non-zero and the phase is 0: decrement the counter and pass the oldest FIFO byte to device input. Returns whether board DMA mode is on |
| `dmaAccept(byte)` | if a DMA-out transfer is active, the counter is non-zero and the phase is 0: decrement the counter, pass the byte to device input, return true. Else false |
| `dmaServiceComplete(filledBurst:interrupts:)` | the service step, below |

**Service step**, in order:
1. If board DMA mode is off, move available device bytes into the FIFO until it holds 16 or
   none are available.
2. If `filledBurst`, the DMA status byte's top two bits become `11` if they were `01`, and
   `01` otherwise; the low six bits are kept. **[compat]**
3. If a transfer is active and either the counter is 0 or the phase is no longer the
   transfer's phase (0 for out, 1 for in), the transfer ends: no longer active; the drain mark
   is cleared if the FIFO is empty; counter 0 → terminal count, otherwise readback cleared;
   interrupt status $10; INT.

### 4.9 Resets and power-on

**Bus-side reset** (part of both resets below and of the bus reset command): selection timer
stopped; any transfer, drain mark and flush request cleared; disconnected (reply dropped,
nothing expected); FIFO emptied; terminal count cleared; counter 0; sequence step 0;
readback cleared (waiting command dropped, except a latched chip reset).

**Chip reset** (command $02, DMA control bit 1, `reset(interrupts:)`, `init`): configuration
keeps only bits 0–2; synchronous period 5, synchronous offset 0, clock conversion 2 (the $09
readback keeps the last written byte); INT and error bits cleared; line cleared; interrupt
status 0; the bus-side reset; nothing busy, nothing waiting. Kept: selection timeout value,
test and configuration 2 values, the $09–$0B readbacks, destination bus ID, the bus phase,
count latch, DMA control and DMA status bytes, the targets.

**`reset(interrupts:)`**: every installed target's `reset()` (clears its pending sense), then a
chip reset.

**`init(is53C90A:targets:)`**: targets with IDs 0–6 are installed, others ignored. Every
register reads 0 (except $0C–$0F = $01); selection timeout 0, clock conversion 2, synchronous
period 5; then a chip reset with a discarded interrupt word.

**Subscript**: get returns the target at 0–7 (7 is always empty), nil for other IDs; set only
acts for 0–6. Replacing the selected ID's target keeps the current reply and partial block.

### 4.10 Selection timer

`selectionRemaining` is the microseconds left (0 when not running). `advanceMicrosecond`:
when positive, decrement; on reaching exactly 0 raise INT. `pass(quietMicroseconds: n)`:
when positive, subtract n without ever raising; the value may go negative, and a negative
value never fires and is reported as such **[compat]** (the host never passes beyond the
deadline it was given).

## 5. How MacXT uses it

`BoardRegisters` builds `ESP(is53C90A: true, targets:)` with the session's targets. The bus
decoder routes an address to the chip when `ESP.register` is non-nil and calls
`readByte`/`writeByte` with the board interrupt word; `Unsupported` errors stop the machine
with their description. Once per SCSI service tick the board: if `takeDMAFlush()` flushes its
SCSI DMA channel; if `dmaWrites` and `dmaWritePrologue()` both hold, runs a send burst that
feeds memory bytes through `dmaAccept`; if `dmaWrites` holds but the prologue returned false,
moves nothing; otherwise runs a receive burst that pulls bytes with `dmaByte()`; and finally
calls `dmaServiceComplete(filledBurst:)` with whether the burst filled. The SCSI path counts
as quiet when `dmaIdle` and the DMA channel is idle. `selectionRemaining` (when positive)
bounds how far the board may skip ahead; skipped time goes to `pass`, single microseconds to
`advanceMicrosecond`. A board reset calls `reset(interrupts:)`. CD changes go through the
`target` subscript.

## 6. Test vectors

All run against the checkpoint build. Registers are written at $02014000 + reg. "st" = reg
$04, "cause" = an acknowledging read of $05, "line" = the board bit. The board interrupt word
starts at $4000_0000 where shown; other bits must survive.

| # | Steps | Expected |
|---|---|---|
| 1 | `register` of $02014000, $0201400F, $02014010, $02014020, $02014021, $02014022, $02014030, $020140C5, $02014100, $02014210, $02015E21, $02016000, $02013FFF | $00, $0F, $00, $20, $21, nil, $20, $05, nil, $00, $21, nil, nil |
| 2 | `init(is53C90A: true)`: read $00…$0F, $20, $21 | `00 ×12`, `01 01 01 01`, `00 00` |
| 3 | 53C90 (not A): write $55 to $0B, read $0B | $00 |
| 4 | descriptions of `command(0xC1)`, `identify(0)`, `identify(0xA0)`; `interrupt` | `…command $C1`, `…message $0`, `…message $A0`; $1000 |
| 5 | read $02014100; write $02014022 | `BusError` write false / write true |
| 6 | write FIFO 1…17; st; FIFO count; read FIFO 17 times | st $40; 16; `01`…`0F`, `11`, then `00` |
| 7 | count latch $34/$12, read counter; command $80; command $00 latch 0 + $80 | `00 00`; `12 34`; `00 00` (65 536) |
| 8 | control $20; timeout value $99; bus ID 3 (empty); command $42 | st $03, line 0, `selectionRemaining` 125 337, non-acknowledging cause $20, readback $00 |
| 9 | continue 125 336 × `advanceMicrosecond`; one more | remaining 1, no INT; then st $83, line 1; cause $20; then st $03, line 0 |
| 10 | control $20; write 0 to $09; timeout $99; command $41 to empty ID | INT at once (st $83, line 1), remaining 0 |
| 11 | timeout 10, select empty ID, `pass(9000)`, `advanceMicrosecond` | remaining −808; never raises (st $03) |
| 12 | targets at 2 and 7: subscript 7, 2, 9; configuration $02, bus ID 2, select | nil, present, nil; selection fails as "nobody answers" (st $83, cause $20) |
| 13 | disk (8 blocks, byte n = n & $FF) at ID 1, control $20: FIFO `12 00 00 00 05 00`, bus ID 1, $41 | st $81, step 4, line 1, readback 0; cause $18, line 0 |
| 14 | then five times: $10, read FIFO, cause | bytes `00 00 01 01 1F`, each cause $10; st $01 after 1st, $03 after 5th |
| 15 | then $10 again | cause $40 (illegal in status phase) |
| 16 | then $11 | st $87, FIFO 2, cause $08, FIFO `00 00` |
| 17 | then $12; then $10 | st $80, cause $20, st $00; then $10 is illegal (cause $40, disconnected) |
| 18 | after a successful selection (INT pending): FIFO 2 bytes, write $01, then $00 | st $83 FIFO 2 after $01; st $C3 after $00 (gross error); cause $18, then st $03, FIFO still 2 (the NOP replaced the flush) |
| 19 | disconnected: $10, $05, $21; bus ID 1 then $C1 | cause $40 each; throws `command $C1` |
| 20 | commands $40, $43, $45 | throw `command $40/$43/$45` |
| 21 | connected: $1A; $41; $91 | cause $40, $40; $91 throws `command $91` |
| 22 | configuration $47; command $02; read $08, $03 | $07, $00 |
| 23 | then configuration $47, command $44; configuration $47, command $00, command $44 | $07 (reset ran again); $47 |
| 24 | control $20, command $03; configuration $40 then command $03 | st $80, line 1, cause $80; no INT, cause $00 |
| 25 | FIFO `C1 12 00 00 00 02 00`, select-with-ATN target 1, ack, $10, read FIFO | $7F (INQUIRY ran with LUN 1) |
| 26 | FIFO `A0 12 …`, $42; empty FIFO, $42 | throw `message $A0`; throw `message $0` |
| 27 | control $30, READ(10) LBA 1 count 1 to target 1, ack; latch $0200; $90; `dmaByte` until nil; `dmaServiceComplete(false)` | before: st $01, counter $0200, `dmaIdle` false, `dmaWrites` false; 512 bytes starting `00 01 02 03`, st $03; after: st $93, line 1, cause $10, `dmaIdle` true |
| 28 | same with latch 100, then `dmaServiceComplete(filledBurst: true)` | 100 bytes; st $91; DMA status $40; cause $10 |
| 29 | writable 8-block disk at ID 0, configuration 7, control $30: FIFO WRITE(10) LBA 2 count 1, $41 | st $80, step 4, cause $18 |
| 30 | then latch $0200, FIFO `AB CD`, $90; `dmaWritePrologue()`; `dmaAccept(n & $FF)` until false; `dmaServiceComplete(false)`; $11, ack, read FIFO; block 2 on the disk | `dmaWrites` true, FIFO 2; true, counter $01FE; 510 accepted, st $03; st $93, cause $10; status byte $00; block starts `AB CD 00 01`, byte 511 $FD |
| 31 | READ(10) 1 block selected, latch 100, $98; then latch $0200, $98 | st $91, cause $10; st $83, counter $0064, cause $10, readback $00 |
| 32 | three `dmaServiceComplete(filledBurst: true)` from DMA status 0; then status $85 and one more | $40, $C0, $40; $45 |
| 33 | configuration $4F, timeout $11, $09←$33, $0A←$44, $0B←$55, FIFO 3 bytes, DMA status $66; control $26 | $08 $07, $09 $33, $0A $44, $0B $55, st $00, FIFO 0, control $26, status $66, `takeDMAFlush()` false, `dmaIdle` true |
| 34 | control $20 (FIFO mode), READ 1 block selected, latch 20, $90; `dmaByte()`; read FIFO; `dmaServiceComplete(false)`; 19 more FIFO reads | nil; $00 with FIFO 16, counter 3; unchanged; last bytes `11 12 13`, st $91, cause $10 |
| 35 | opcode $FF to target 1 (CHECK CONDITION), ack, `reset(interrupts:)`, REQUEST SENSE on the target | sense all clear (`70 00 00 …`); without the reset: status byte $02 via $11, sense key 5 ASC $20 |

## 7. Not modelled

Target mode and reselection; synchronous transfers and the period/offset registers' effect;
parity; FIFO-mode data out; selection with DMA; select-with-ATN-and-stop and three-byte ATN
selection ($43, $45, and $40 reselect); set/reset ATN ($1A/$1B) — they are illegal; target
disconnect and reconnect; arbitration and real bus timing other than the selection timeout;
the 53C90A's extra features beyond its configuration-2 readback.
