# NCR53C90 — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTChips/NCR53C90SCSI/` (library product `NCR53C90SCSI`), the NCR
53C90 / 53C90A SCSI controller ("ESP") of NeXT boards at $02014000, plus the board's SCSI DMA
control and FIFO-status bytes at $02014020/$02014021, acting as initiator (ID 7) to image
targets at IDs 0–6.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/NCR53C90SCSI/ESP.swift` (MacXT HEAD dfa9050) and
the package's test file. NetBSD `next68k/include/cpu.h` documents the address ($02014000,
NEXT_P_SCSI), the DMA CSR ($02000010) and the interrupt bit; NCR's data sheet is not held, so
the subset modelled is what NeXTSTEP's driver and the ROM use. Policy choices are marked
**[compat]**. Unreached paths throw rather than invent behaviour.

Notation: bit 0 is least significant. "INT" = status register bit 7. Phase values: 0 DATA
OUT, 1 DATA IN, 3 STATUS, 7 MESSAGE IN.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NCR53C90SCSI` and test target `NCR53C90SCSITests` of `Packages/MacXTChips/Package.swift` (tools 6.0, macOS 14+). Depends on `SCSITargetKit`. |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/NCR53C90SCSI/ESP.swift` | 498 | The `ESP` value type: address decode, registers, FIFO, dual-rank command register, command execution, selection timeout, DATA IN/OUT through PIO or the board DMA, interrupt line, resets. |
| `Tests/NCR53C90SCSITests/ESPTests.swift` | 18 | Swift Testing; see Part 4. |

Uses from SCSITargetKit: `SCSITarget` (value type, stored per ID) — `execute(_:) -> Reply`,
`write(_:) -> Bool`, `blockSize`, `reset()`; `Reply.data`, `.status` (settable), `.message`,
`.dataOut`.

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public struct ESP` | One controller. |
| `struct BusError: Error` | `address: UInt32`, `write: Bool`. |
| `enum Unsupported: Error, CustomStringConvertible` | `command(UInt8)` → "Unimplemented ESP command $" + uppercase hex; `identify(UInt8)` → "Unimplemented ESP message $" + uppercase hex. |
| `static let interrupt: UInt32 = 0x0000_1000` | Board interrupt bit. |
| `static func register(_ address: UInt32) -> UInt32?` | 3.2. |
| `subscript(target id: Int) -> SCSITarget?` | Get: target at 0–7 (7 is always nil), nil out of range. Set: only IDs 0–6; others ignored. Replacing a target mid-command keeps the reply already produced. |
| `init(is53C90A: Bool, targets: [Int: SCSITarget] = [:])` | Installs targets with IDs 0–6 (others dropped), then chip hard reset (3.10) with a discarded interrupt word. |
| `mutating func reset(interrupts:)` | Every target's `reset()`, then hard reset. DMA control/status bytes are kept. |
| `mutating func readByte(at: UInt32, interrupts:) throws -> UInt8` | 3.3. |
| `mutating func writeByte(_: UInt8, at: UInt32, interrupts:) throws` | 3.4. |
| `mutating func advanceMicrosecond(interrupts:)` | 3.8. |
| `var selectionRemaining: Int` | Selection-timeout microseconds left (0 = none). |
| `mutating func pass(quietMicroseconds count: Int)` | If a timeout is running, subtract `count` (no interrupt, may go ≤ 0 — **[compat]** a negative value never fires). |
| `var dmaIdle: Bool` | No DMA transfer active, no FIFO drain pending, no flush pending. |
| `mutating func takeDMAFlush() -> Bool` | Returns and clears the flush-pending flag. |
| `mutating func dmaByte() -> UInt8?` | 3.9. |
| `var dmaWrites: Bool` | DMA transfer active in the DATA OUT direction. |
| `mutating func dmaWritePrologue() -> Bool` | 3.9. |
| `mutating func dmaAccept(_ byte: UInt8) -> Bool` | 3.9. |
| `mutating func dmaServiceComplete(filledBurst: Bool, interrupts:)` | 3.9. |

`interrupts` is the board's interrupt-status word; only `interrupt` is changed.

---

## Part 3 — Detailed behaviour (ESP.swift)

### 3.1 State

Variant flag (53C90A or not); 8 target slots; selected ID; current reply (optional) and data
offset; DATA OUT assembly buffer and bytes still expected; flags dmaActive, dmaOut,
dmaDrainPending, flushPending; selection-timeout microseconds; DMA control byte, DMA status
byte; transfer-count write latch (low, high); transfer counter (32-bit); FIFO (≤ 16 bytes);
command register pair (current, next); flags inProgress, waiting; status; phase; select bus
ID; interrupt status; sequence step; configuration; timing[0…4] = (selection timeout, sync
period, sync offset, clock conversion, test); latched[0…2] = read-back of clock conversion,
test, configuration 2.

Status bits: TC $10, error bits $68 (gross error $40 among them), INT $80.
Interrupt-status bits: function complete $08, bus service $10, disconnect $20, illegal
command $40, bus reset $80.
DMA control bits used: $02 chip reset, $04 flush, $10 DMA mode (board DMA moves data), $20
interrupt enable.

### 3.2 Address decode

If address ∉ [$02014000, $02016000): nil. o = address AND $12F (address bits 12, 7, 6, 4 are
ignored, giving aliases). Return o if o ≤ $0F or o = $20 or $21; else nil.

### 3.3 readByte

Undecodable → throw BusError(write: false).

| Reg | Returns / effect |
|---|---|
| $00 / $01 | low / high byte of the transfer counter |
| $02 | FIFO: if non-empty pop the first byte (if now empty and no DMA active, clear drain-pending). Else if DMA mode ($10) is off and a DATA-IN byte is available via transferByte (3.9): run dmaServiceComplete(filledBurst: false) and return that byte. Else 0. |
| $03 | current command |
| $04 | (status AND $F8) OR (phase AND 7) |
| $05 | interrupt status. If INT is set: interrupt status := 0, clear status error bits $68, then lower the interrupt (3.7) — which may start a waiting command and may throw. Sequence step is not cleared. |
| $06 | sequence step |
| $07 | FIFO count |
| $08 | configuration |
| $09, $0A | latched[0], latched[1] |
| $0B | latched[2] on 53C90A; 0 on 53C90 (identifies the older chip) |
| $20 | DMA control |
| $21 | DMA status |
| $0C–$0F | $01 **[compat]** |

### 3.4 writeByte

Undecodable → throw BusError(write: true).

| Reg | Effect |
|---|---|
| $00 / $01 | transfer-count latch low / high (not the counter) |
| $02 | FIFO push; if already 16 bytes, overwrite entry 15 and set status $40 |
| $03 | command (3.5) |
| $04 | select bus ID |
| $05, $06, $07 | timing[0], [1], [2] |
| $08 | configuration |
| $09 | latched[0] and timing[3] |
| $0A | latched[1] and timing[4] |
| $0B | latched[2] |
| $20 | DMA control := value; bit 2 → flush pending; bit 1 → hard reset (3.10); then bit 5 set → set the line if INT is set; bit 5 clear → clear the line. |
| $21 | DMA status := value |
| $0C–$0F | ignored |

### 3.5 Command register (dual rank)

On write of `value`:
1. If next AND $7F = $02 (a chip reset is pending in the second rank) and value AND $7F ≠ 0:
   the value is dropped. Otherwise next := value and, if a command is waiting, set status $40.
2. If next AND $7F is $02 or $03: start(next) immediately and stop (current is not changed).
   **[compat]** Because a chip reset stays in the second rank, any later non-NOP command
   re-runs the chip reset; a NOP clears it.
3. Else if inProgress: waiting := true. Else current := next, next := 0, start(current).

clearCommand: current := 0; unless next AND $7F = $02: next := 0, waiting := false.
finishCommand: inProgress := false; if waiting: current := next, next := 0, waiting := false,
start(current).

### 3.6 start(value)

1. inProgress := true.
2. Group = value AND $70. If group ≠ 0 and (no reply: group ≠ $40; reply present: group ≠
   $10): illegal (3.7) and stop. (Disconnected: misc + selection group only; connected: misc
   + initiator group only. No target mode.)
3. If value bit 7 (DMA) set: counter := latch (low | high << 8), 0 meaning $10000; clear TC.
4. By value AND $7F:

- **$00 NOP**: finishCommand.
- **$01 Flush FIFO**: empty FIFO; finishCommand.
- **$02 Reset chip**: hard reset (3.10).
- **$03 Reset SCSI bus**: every target reset(); soft reset (3.10). If configuration bit 6
  clear: interrupt status := $80, phase := 0, raise. Else finishCommand.
- **$41 Select without ATN / $42 Select with ATN**:
  - sequence step := 0. id = select bus ID AND 7.
  - No target at id, or id = configuration AND 7 (own ID): phase := 3, interrupt status :=
    $20, clearCommand, selection timeout := timing[0] × 8192 × timing[3] / 20 (integer
    microseconds; fixed 20 MHz clock **[compat]**). If that is 0, raise now; otherwise the
    timer raises later (3.8). Stop.
  - DMA bit set: throw `command(value)`.
  - cdb := FIFO contents. For $42: identify := first byte removed (0 if FIFO empty); if
    identify AND $B8 ≠ $80, throw `identify(identify)`; if the remaining cdb has more than one
    byte, cdb[1] := (cdb[1] AND $1F) | (identify AND 7) << 5 (LUN from IDENTIFY).
  - Empty FIFO; selected := id; reply := target.execute(cdb); data offset 0; clear DATA OUT
    buffer; expected := reply.dataOut. phase := 0 if expected > 0, else 3 if reply data is
    empty, else 1. sequence step := 4; interrupt status := $18; clearCommand; raise.
- **$10 Transfer information**:
  - If phase 0, reply present and expected > 0: DMA bit required (else throw
    `command(value)`); dmaActive := true, dmaOut := true. Stop (interrupt comes from 3.9).
  - Else require phase 1, reply, and data offset < data length; else illegal.
  - DMA bit: dmaActive := true, drain-pending := true. Stop.
  - PIO: if FIFO has 16 bytes: status $40, illegal. Else push the next data byte, offset += 1,
    phase := 3 at the end. Counter untouched. Interrupt status := $10; raise.
- **$18 Transfer pad**: require reply and (phase 1, or phase 0 with expected > 0); else
  illegal. Phase 0: while phase is 0 and counter > 0: counter −= 1, deliver a zero byte to the
  device (3.9 device receive). Phase 1: discard min(counter, remaining data) bytes (offset and
  counter adjusted), phase 3 if all consumed. Then counter = 0 → set TC, else clearCommand.
  Interrupt status := $10; raise.
- **$11 Initiator command complete**: DMA bit → throw `command(value)`. Require phase 3,
  FIFO ≤ 14 bytes, reply; else illegal. Push reply.status and reply.message; phase := 7;
  interrupt status := $08; raise.
- **$12 Message accepted**: require phase 7 else illegal. reply := none, offset 0, expected
  0, phase 0, interrupt status := $20, raise.
- **$44 Enable selection**: finishCommand.
- **$40, $43, $45**: throw `command(value)`.
- anything else: illegal.

A throw leaves inProgress true.

### 3.7 Interrupt helpers

- illegal: clearCommand; interrupt status |= $40; raise.
- raise: if INT already set, nothing. Else set INT; if DMA control bit 5 set, set the line.
- lower: if INT clear, nothing. Else clear INT, clear the line, finishCommand.

Raising does not end the command: inProgress stays true until the interrupt status is read,
so commands written meanwhile wait and start then.

### 3.8 Selection timeout

advanceMicrosecond: if timeout > 0: decrement; on reaching 0, raise.

### 3.9 Data transfer with the board DMA

- transferByte (DATA IN source): requires dmaActive, counter > 0, phase 1, reply, offset <
  length. Returns data[offset]; offset += 1; counter −= 1; at the end phase := 3. Count
  decrements when the device supplies the byte, not when memory is written.
- dmaByte: nil unless DMA mode ($10) on. If the FIFO is non-empty and drain-pending: pop
  (clear drain-pending if FIFO now empty and no DMA active). Else transferByte.
- device receive(byte) (DATA OUT sink): append to the block buffer; expected −= 1. If the
  selected slot has no target: reply.status := 2, expected := 0, phase := 3, stop. When the
  buffer holds blockSize bytes: target.write(block); if not true, reply.status := 2 and
  expected := 0; clear the buffer; if expected = 0, phase := 3.
- dmaWritePrologue: while FIFO non-empty, counter > 0 and phase 0: counter −= 1, device
  receive(FIFO pop). Return whether DMA mode is on.
- dmaAccept(byte): if dmaWrites, counter > 0 and phase 0: counter −= 1, device receive, true.
  Else false.
- dmaServiceComplete(filledBurst, interrupts) — called by the board once per bus tick:
  1. If DMA mode is off: move DATA-IN bytes via transferByte into the FIFO until 16 or none.
  2. If filledBurst: DMA status top two bits := 11 if they were 01, else 01 (lower six bits
     kept). **[compat]** (a guess, not hardware evidence).
  3. Stop unless dmaActive and (counter = 0 or phase ≠ (0 if dmaOut else 1)).
  4. dmaActive := false, dmaOut := false; if FIFO empty, drain-pending := false. Counter 0 →
     set TC; else clearCommand. Interrupt status := $10; raise.

### 3.10 Resets

- Soft reset: timeout 0; dmaActive, dmaOut false; expected 0; drain-pending and
  flush-pending false; reply none; offset 0; FIFO empty; clear TC; counter 0; sequence step 0;
  clearCommand.
- Hard (chip) reset: configuration &= 7; FIFO empty; timing[1] := 5, timing[2] := 0,
  timing[3] := 2; clear INT and error bits; clear the line; interrupt status 0; soft reset;
  inProgress := false; waiting := false. timing[0], timing[4], latched[], select bus ID,
  phase and the DMA bytes are kept. **[compat]**

Initial state after `init`: all zero except timing = [0, 5, 0, 2, 0].

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `fifoAndTargetBoundary` | A target installed at ID 0 is reachable by subscript; FIFO write, count and read; reset keeps media; DMA idle after reset; address 0 throws BusError. |

Board-level coverage lives in MacXT's tests (ESP/SCSI DMA). A clean-room team should write
tests for every command path in 3.6 and every DMA helper in 3.9.

## Part 5 — Not modelled
Target mode, reselection, synchronous transfer timing, parity, PIO DATA OUT, DMA selection,
select-with-ATN-and-stop / ATN3 ($43, $45), disconnect/reconnect by targets, real bus timing
beyond the selection timeout.
