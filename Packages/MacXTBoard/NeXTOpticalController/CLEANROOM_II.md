# NeXTOpticalController — Clean Room II specification

| | |
|---|---|
| Module | `NeXTOpticalController` (target in `Packages/MacXTBoard/Package.swift`, sources in `NeXTOpticalController/Sources/NeXTOpticalController/`) |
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

The original NeXT computer shipped with a magneto-optical drive. Between the drive and the
system bus sits the optical storage processor: a small register file for drive commands
(track, sector, sector count, drive command/status), a formatter, and a Reed–Solomon error
correction engine that works on one sector at a time in a pair of sector buffers. A sector
holds 1024 bytes of user data; on the disk it is stored as a 36 × 36 byte block (1296 bytes)
with parity rows and columns added. Data reaches the buffers from memory, and goes back to
memory, through one of the board's DMA channels.

The emulator never attaches a drive. What it models is the register file and the ECC
engine's memory-to-buffer passes — enough for the ROM power-on test and for NeXTSTEP's
driver to probe the controller and find no disk. Anything that would need the drive simply
never finishes.

The Reed–Solomon arithmetic itself is not part of this module: it is
`ReedSolomon.encodeSector(_:)` and `ReedSolomon.decodeSector(_:)` from the `OpticalECC`
product of `MacXTChips`. This module decides when they run and on which buffer.

The module is a value type driven by its host. It has no clock: the host calls `eccStep`
repeatedly while `eccPending` is true, at a pace of its own choosing.

## 3. Public interface (fixed)

```swift
import OpticalECC

public protocol OpticalDMA {
    mutating func opticalRead(into buffer: inout OpticalController.Buffer, ram: [UInt8], interrupts: inout UInt32) throws
    mutating func opticalWrite(from buffer: inout OpticalController.Buffer, ram: inout [UInt8], interrupts: inout UInt32) throws
}

public struct OpticalController {
    public enum Unsupported: Error, CustomStringConvertible {
        case eccBufferState, floppySelect
        public var description: String { get }
        // eccBufferState → "Unimplemented optical ECC buffer state"
        // floppySelect   → "Unimplemented optical control: floppy select"
    }

    public static let interrupt: UInt32 = 0x0000_2000
    public static let eccStepClocks = 250
    public static let dataSize = 1024, diskSize = 1296

    public struct Buffer {
        public var data = [UInt8](repeating: 0, count: OpticalController.diskSize)
        public var size = 0
        public var limit = OpticalController.dataSize
        public init()
    }

    public private(set) var eccPending: Bool      // false after init
    public init()
    public static func register(_ address: UInt32) -> Int?
    public mutating func reset(interrupts: inout UInt32)
    public func readByte(_ register: Int) -> UInt8
    public mutating func writeByte(_ value: UInt8, register: Int, interrupts: inout UInt32) throws
    public mutating func eccStep<DMA: OpticalDMA>(dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws
}
```

`interrupts` is the host's interrupt-status word. The controller only ever sets or clears its
own bit (`interrupt`, bit 13); every other bit must come back unchanged.

### 3.1 The buffer contract with the DMA side

A `Buffer` is a 1296-byte array plus two counters. Their meaning depends on direction, and the
conforming DMA type relies on it:

- **Into the buffer** (`opticalRead`, memory → buffer): the DMA side stores bytes at
  `data[size]`, `data[size+1]`, …, incrementing `size`, and stops when `size == limit` or it
  runs out of data.
- **Out of the buffer** (`opticalWrite`, buffer → memory): the DMA side takes the byte at
  `data[limit − size]`, decrementing `size`, and stops when `size == 0` or memory has no
  room. So a full buffer drains from index 0 upward.

The controller learns whether the DMA side did anything only by comparing `size` before and
after the call. `ram` is passed straight through; the controller never touches it.

## 4. Programming model

### 4.1 Where the registers are

The processor answers in the physical range $02012000 up to but not including $02014000. The
register block is 32 bytes long and repeats throughout that range. Of each 32-byte block,
offsets $00–$16 are live and $17–$1F are not.

`register(address)` returns `address & $1F` for a live address and nil otherwise (offset above
$16, or outside the range). The host hands that number to `readByte`/`writeByte`.

**[compat]** `readByte` and `writeByte` accept only 0…$16. Any other register number is a
programming error and traps (the process stops); it is not ignored.

### 4.2 Register map

| Reg | Name | Read gives | Write does |
|---|---|---|---|
| $00 | track, high byte | last value written | store |
| $01 | track, low byte | last value written | store |
| $02 | sector | last value written AND $0F (upper nibble, the increment, reads 0) | store whole byte |
| $03 | sector count | last byte written | store; also sets the internal sector count (4.3) |
| $04 | status | status byte | see 4.4 |
| $05 | interrupt mask | last value written | store |
| $06 | control 2 (CSR2) | last value written | store, then side effects (4.5) |
| $07 | control 1 (CSR1) | last value written | store, then side effects (4.6) |
| $08 | drive command/status, high | last value written, or 0 after a read-status command | store |
| $09 | drive command/status, low | as $08 | store |
| $0A | error status | engine's error code | ignored (read-only) |
| $0B | ECC correction count | engine's count | ignored (read-only) |
| $0C–$16 | init, format, mark, and flag registers | last value written | store, no other effect |

All registers, including the read-only pair, start at 0. Reading never changes anything and
never touches `interrupts`.

### 4.3 Internal state that is not a register

- **Sector count**: 0 at power-on and after `reset`. Writing register $03 with v sets it to v,
  or to 256 if v is 0. It is never decremented. **[compat]** (So "sector count is 0" can only
  be true before register $03 has ever been written.)
- **Direction** of the current pass: towards the disk (a *write* pass, memory data goes into
  the buffers) or from the disk (a *read* pass).
- **Phase** of the engine: *idle*, *loading* (taking data from memory), *coding* (running or
  waiting to run ECC), *unloading* (giving a buffer back to memory), *parked* (waiting for a
  drive to take an encoded sector). Idle at power-on.
- **Repeat**: a flag meaning "one more sector follows in the other buffer". Set when a pass
  starts while CSR2 $10 is set; cleared only when the extra sector is begun (4.8) or by
  `reset`. **[compat]** It is *not* cleared by the CSR1 abort (writing 0 to CSR1), so a pass
  aborted with repeat outstanding leaves it set for the next pass, which then runs two
  sectors even if CSR2 $10 is now clear.
- **Two buffers**, each a `Buffer`. At any time one of them is the *intake* (where memory
  data arrives and where ECC runs) and the other the *outlet* (what is handed back to
  memory). At power-on buffer 0 is the intake. "Swap" exchanges the two roles; it never moves
  bytes.
- **Step pending** = the public `eccPending`.

### 4.4 Status and the interrupt line

The status register only ever gains two bits, both set by the engine:

| Bit | Meaning |
|---|---|
| $80 | data error (ECC failure or DMA starvation; the cause is in register $0A) |
| $08 | ECC done |

Writing register $04 with v:
- if v has bit 1 ($02, floppy select) set: throw `Unsupported.floppySelect`. Nothing changes,
  not even the interrupt line;
- otherwise every status bit that is 1 in (v AND $FC) is cleared. Bits 0 and 1 of v have no
  effect.

**Interrupt line rule.** After every `writeByte` that does not throw (to any register), and
every time the engine sets a status bit, the line is recomputed: `interrupt` is set in
`interrupts` if (status AND mask) ≠ 0, otherwise it is cleared. Nothing else touches it,
apart from `reset`. In particular, an `eccStep` that sets no status bit leaves the line as it
was.

### 4.5 CSR2 (register $06)

| Bit | Meaning |
|---|---|
| $04 | swap: on this write, exchange intake and outlet |
| $08 | clear: on this write, set `size` to 0 and `limit` to 1024 in **both** buffers (contents kept) |
| $10 | two-sector mode: a pass started while this is set processes a second sector (repeat) |
| $20 | disk-sized data: the memory side supplies 1296-byte encoded sectors instead of 1024 bytes |
| $40 | ECC bypass |
| others | stored, no effect |

The written value is kept and read back whole. If both $04 and $08 are set, the swap happens
and then both buffers are cleared (order is unobservable). The bits $20, $40 and $10 are read
from the *current* CSR2 each time the engine needs them, not latched at start.

### 4.6 CSR1 (register $07)

The written value is kept and read back whole. Then, in this order:

1. value exactly 0 — **abort**: phase idle, step pending false, registers $0A and $0B become 0.
   Status, buffers and the repeat flag are untouched.
2. bit $80 — start a **read** pass (4.7).
3. bit $40 — start a **write** pass. Because a start is ignored unless the engine is idle,
   writing $C0 starts a read pass only.
4. bit $20 — **read drive status**: registers $08 and $09 become 0 (there is no drive to report).

Other bits are stored only.

### 4.7 Starting a pass

A start does nothing at all unless the phase is idle. Otherwise:
- the direction is recorded;
- if CSR2 $10 is set, repeat becomes true (if it is clear, repeat keeps its old value);
- write pass: the intake's `size` becomes 0 and its `limit` 1024; phase becomes loading;
- read pass: phase becomes coding; the buffers are not touched;
- step pending becomes true.

### 4.8 One engine step (`eccStep`)

If step pending is false, the call does nothing. Otherwise step pending is cleared first; each
phase below says whether it is set again ("stays pending"). The call makes at most one phase
transition. Errors thrown leave whatever state changes had already been made.

Two buffer transformations are used:

**Encode.** If ECC bypass ($40) and disk-sized ($20) are both set, no ECC runs: the only effect
is a swap, and only if CSR2 $10 is set and repeat is false. Otherwise the intake's `limit`
must be 1024 (else throw `eccBufferState`); the intake's `size` and `limit` become 1296,
`encodeSector` is applied to its data, and the buffers swap.

**Check.** If ECC bypass is set and disk-sized is clear, no ECC runs: the only effect is a
swap, and only if CSR2 $10 is set and repeat is true. Otherwise the intake's `size` must be
1296 (else throw `eccBufferState`); its `size` and `limit` become 1024 and `decodeSector` is
applied to its data. On success with n corrections: if register $0B is 0 it becomes
min(n, 255) (the first count is latched until an abort). On failure: register $0A becomes $01
and status $80 is set. In both cases the buffers then swap.

**Ending a sector.** If repeat is true: repeat becomes false and the second sector begins at
once — for a write pass the intake's `size` becomes 0 (limit unchanged) and the phase loading;
for a read pass the phase coding — and the step stays pending. If repeat is false: phase idle,
not pending, and if ECC bypass is set, status $08 (ECC done) is set.

Per phase:

| Phase | What one step does |
|---|---|
| idle | nothing more (not pending) |
| loading | If intake `size` < `limit`: set the intake `limit` to 1296 if CSR2 $20 is set, else 1024; call `opticalRead` once with the intake. If `size` did not change: register $0A becomes $08 (starved) and status $80 is set. Then, whether or not a read was made, if intake `size` equals `limit` the phase becomes coding. Stays pending. |
| coding, write pass, bypass set | Check, then end the sector. |
| coding, write pass, bypass clear | Encode; phase parked; if the sector count is exactly 1, set status $08. Stays pending. |
| coding, read pass, bypass set | If CSR2 $10 is set, the intake's `size` and `limit` become 1024. Encode. Phase unloading. Stays pending. |
| coding, read pass, bypass clear | If the intake `size` is not 1296, nothing happens and it stays pending (a sector from a disk never arrives). Otherwise Check; if the sector count is 0, set status $08; phase unloading; stays pending. **[compat]** |
| unloading | Call `opticalWrite` once with the outlet. If its `size` did not change, end the sector. If its `size` is now 0, call `opticalWrite` a second time (the DMA side uses this to flush) and end the sector. Otherwise stay pending. |
| parked | If the outlet `size` is 0 (only possible if software cleared or swapped the buffers): end the sector, and then, if the phase is now idle and the sector count is above 0, start a write pass (4.7). Otherwise stay pending. **[compat]** Without a drive, a parked engine stays parked forever. |

Note the asymmetry that the two transformations produce, all of it observable through the DMA
traffic:
- a write pass with ECC on fills 1024 bytes, encodes, and parks for ever;
- a write pass with bypass and no $20 is a pure fill: 1024 bytes in, no ECC, ECC done;
- a write pass with bypass and $20 fills 1296 bytes and *decodes* them;
- a read pass with bypass encodes whatever the intake holds and gives all 1296 bytes back;
- a read pass with ECC on waits for ever.

### 4.9 Reset

`init()` and `reset(interrupts:)` give the same state: every register 0, sector count 0,
phase idle, repeat false, not pending, buffer 0 as intake, both buffers fresh (`init()`).
`reset` also clears `interrupt` in `interrupts` and nothing else in it.

## 5. How MacXT uses it

`BoardRegisters` (in `MacXTCore`) owns one `OpticalController`. Its bus decoder sends physical
addresses in $02012000…$02013FFF whose low five bits are at most $16 to
`readByte(Int(a & 0x1F))` / `writeByte(_:register:interrupts:)`, with the board's
interrupt-status word. A thrown `Unsupported` propagates out of the bus access and stops
emulation with its description.

The DMA side is NeXTDMA's `DMAController`, which conforms to `OpticalDMA` and moves bytes
through its optical channel.

`BusTiming` calls `opticalECCStep` → `eccStep` whenever `eccPending` is true and the optical
due time has come; after each step it sets the next due time
`eccStepClocks × base CPU MHz` clocks later (rounded up in units of 25). `eccPending` is also
part of the board's quiet-time outlook, so the CPU batch loop stops at the next step.
A board reset calls `reset(interrupts:)`.

## 6. Test vectors

`D` is a test DMA type that follows 3.1 exactly: `opticalRead` copies from a byte queue until
`limit` or the queue is empty; `opticalWrite` appends `data[limit − size]` to a log until
`size` is 0. "reads"/"writes" count calls. Registers are written in the order shown.

| # | Steps | Expected |
|---|---|---|
| 1 | `register` of $02012000, $02012016, $02012020, $02013FF6 | 0, $16, 0, $16 |
| 2 | `register` of $02012017, $0201201F, $02011FFF, $02014000 | nil each |
| 3 | write $F3→$02, $00→$03, $77→$0A, $66→$0B, $99→$16, $AB→$06; read the same | $03, $00, $00, $00, $99, $AB |
| 4 | mask $08; write $03 to $04 | throws `floppySelect` ("Unimplemented optical control: floppy select") |
| 5 | `interrupts` = $4000_0001. Queue 0,1,…,255,0,…(1024 bytes). mask $08, CSR2 $40, CSR1 $40; step until not pending | 2 steps; after step 1 status $00, `interrupts` $4000_0001, pending; after step 2 status $08, `interrupts` $4000_2001, not pending; reads 1, writes 0 |
| 6 | after 5: write $08 to $04 | status $00; `interrupts` $4000_0001 |
| 7 | after 6: mask $08, CSR1 $80; step until not pending | 2 steps; writes 2; 1296 bytes logged; log starts 0,1,2,3; log[32…39] = 151,46,179,10,32,33,34,35; sum of log[1024…1295] = 42808, log[1024…1031] = 144…151; status $08 |
| 8 | queue 4096 × $A5; mask $FF; CSR1 $40; 5 steps | reads 1, log empty, status 0, `interrupts` 0, still pending after every step |
| 9 | after 8: CSR2 $08; 4 steps | not pending after the first; reads still 1; status 0 (sector count 0, so no restart) |
| 10 | queue 4096 × $A5; $01→$03; mask $08; CSR1 $40; 3 steps | step 1: status 0, pending; step 2: status $08, `interrupts` $2000, pending; step 3 same; reads 1 |
| 11 | as 8 but $02→$03 first; 3 steps; then CSR2 $08; 3 more steps | after the clear: step 1 pending, reads 1; step 2 reads 2, 1024 more bytes taken (queue 2048 left); step 3 reads 2 |
| 12 | empty queue; mask $80; CSR1 $40; 2 steps | after each: status $80, reg $0A = $08, `interrupts` $2000, pending; reads 1 then 2 |
| 13 | after 12: CSR1 $00 | reg $0A $00, status still $80, `interrupts` still $2000, not pending |
| 14 | after 13: $12→$08, $34→$09; read; then CSR1 $20; read $07, $08, $09 | $12, $34; then $20, $00, $00; not pending |
| 15 | after 14: `reset` | status 0, mask 0, `interrupts` 0 |
| 16 | CSR1 $80 (ECC on, empty queue); 10 steps; then CSR1 $40; 1 step | pending throughout; reads 0, writes 0, status 0 (the write start is ignored) |
| 17 | queue 2048 bytes; mask $08; CSR2 $50; CSR1 $40; step until not pending | 4 steps, reads 2, queue empty, status $08 only after step 4 |
| 18 | queue 1296 × $00; mask $88; CSR2 $60; CSR1 $40; step until not pending | 2 steps, reads 1, status $08, $0A $00, $0B $00, `interrupts` $2000 |
| 19 | as 18 but queue byte 5 = $11 | as 18 except $0B = $01 |
| 20 | as 18 but queue bytes 3k = k+1 for k in 0…39 | 2 steps, status $88, $0A $01, $0B $00, `interrupts` $2000 |
| 21 | queue 8192 × 3; CSR2 $50, CSR1 $40, CSR1 $00, CSR2 $40, CSR1 $40; step until not pending | 4 steps, reads 2, 2048 bytes taken (repeat survived the abort) |
| 22 | fresh; CSR2 $40; CSR1 $C0; step until not pending | 2 steps, reads 0, writes 2, 1296 bytes logged |
| 23 | queue 1024 bytes; CSR2 $60; CSR1 $40; 4 steps | each step: reads +1, still pending (starved at 1024 of 1296); no throw |
| 24 | `readByte(23)` on a fresh controller | traps (process exits by signal) |

## 7. Not modelled

Any optical drive: seek, read, write, verify, eject, spin and drive status; the formatter's
disk-side modes and timing; sector and track auto-increment; floppy select on later boards
(throws instead); bits of CSR1, CSR2 and the flag registers other than those listed above.
