# Intel82077 — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTChips/Intel82077/` (library product `Intel82077`), the Intel
82077 floppy disk controller of NeXT 68040 boards with one image-backed 3.5" drive (drive 0),
plus the NeXT board's floppy control byte. Part 6 is the same controller on a board with no
drive (`DrivelessFloppy`).
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/Intel82077/Floppy.swift` (MacXT HEAD 2da2c08)
and the package's test file. FORMAT's fill byte and supplied C/H/R/N IDs follow Intel
290410-001 §6.1.7. NeXT wiring, event delays and the read/write end-of-cylinder result are
compatibility policy, marked **[compat]**. Not cycle-accurate.

Notation: bit 0 is least significant. Times are in microseconds (the consumer's clock).
"fail(s1, s2)" = ST0 |= $40 (abnormal termination), ST1 |= s1, ST2 |= s2.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `Intel82077` and test target `Intel82077Tests` of `Packages/MacXTChips/Package.swift` (tools 6.0, macOS 14+). Depends on `EmulatorMedia` (package `MacXTHost`). |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/Intel82077/Floppy.swift` | 365 | `FloppyDMA` protocol and the `Floppy` value type: media insert/eject, register read/write, command collection and execution, timed events, sector transfer through DMA. Imports EmulatorMedia and Foundation. |
| `Tests/Intel82077Tests/FloppyTests.swift` | 34 | Swift Testing; see Part 4. |
| `Sources/Intel82077/DrivelessFloppy.swift` | 155 | The `DrivelessFloppy` value type: the controller of a board with no drive. Part 6. Imports nothing. |
| `Tests/Intel82077Tests/DrivelessFloppyTests.swift` | 178 | Swift Testing; see 6.8. |

Uses `Media` from EmulatorMedia: `byteCount`, `isWritable`, `read(range) -> Data?`,
`write(bytes, at:) -> Bool`.

---

## Part 2 — Public interface (must match exactly)

### 2.1 `public protocol FloppyDMA`
Board-supplied DMA (NeXTDMA's `DMAController` conforms):
- `mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws` — pulls bytes from `nextByte` until it returns nil or the channel stops.
- `mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws` — offers bytes until `accept` returns false or the channel stops.

### 2.2 `public struct Floppy`

| Member | Behaviour |
|---|---|
| `init()` | All state zero/empty, no media, no DMA, deadline nil, work idle. |
| `enum Unsupported: Error, Equatable, CustomStringConvertible` | `command(UInt8)` → "Unimplemented floppy command $XX" (2 uppercase hex digits); `pretrack(UInt8)` → "Unimplemented floppy write precompensation track N" (decimal). |
| `enum ImageError: Error, CustomStringConvertible` | `size(Int)` → "A floppy disk image is 737,280, 1,474,560 or 2,949,120 bytes long, not N" with N comma-grouped. |
| `static let interrupt: UInt32 = 0x80` | Board interrupt bit. |
| `static let sizes = [737_280, 1_474_560, 2_949_120]` | 720 KB, 1.44 MB, 2.88 MB. |
| `var hasMedia: Bool` | |
| `private(set) var hasDMA: Bool` | Set from the board control byte (3.3). |
| `private(set) var deadline: UInt64?` | Time of the next scheduled `event`; nil = none. |
| `mutating func insert(_ disk: Media) throws` | 3.2. |
| `mutating func eject()` | 3.2. |
| `mutating func read(_ offset: UInt32, interrupts:) -> UInt8` | 3.3. |
| `mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts:) throws` | 3.3. |
| `mutating func reset(interrupts:)` | 3.4. |
| `mutating func event<DMA: FloppyDMA>(now:, dma: inout DMA, ram: inout [UInt8], interrupts:) throws` | 3.8. The consumer calls it when `now ≥ deadline`. |

---

## Part 3 — Detailed behaviour (Floppy.swift)

### 3.1 State

DOR, data rate (2 bits), MSR; irq flag; motor; implied-seek flag; step rate (4 bits);
cylinder, head, sector; present cylinder (reported by SENSE INTERRUPT); ST0, ST1, ST2; command byte being collected
(optional); parameter list; result list; work = idle | poll | interrupt | transfer(operation
read/write/format, sectors remaining, fill byte, byte buffer, position). Transfer unit length
is 4 bytes (an ID) for format, 512 otherwise.

Derived: drive 0 selected ⇔ DOR AND 3 = 0. Sectors per track = byteCount / (80 × 2 × 512)
(9, 18, 36). Sector time = one revolution ÷ sectors per track, rounded down: the disk turns
at 300 rpm, 200,000 µs a revolution, so 22,222 (720 KB), 11,111 (1.44 MB), 5,555 (2.88 MB);
1,000 with no media. **[compat]** a sector's share of a turn stands for all rotational delay.
Required data rate: 720 KB → 2, 1.44 MB → 0, 2.88 MB → 3, no media → none.

### 3.2 Media

- insert: size not in `sizes` → throw `size(count)`. Install; motor off; cylinder, head,
  sector := 0.
- eject: remove media; motor off.

### 3.3 Registers (offset as decoded by the board)

**Read:**
| Off | Value |
|---|---|
| 0 (SRA) | ($80 if irq) OR ($00 if drive 0 selected and media present and read-only, else $02) |
| 1 | $C0 |
| 2 (DOR) | (DOR AND $0F) OR ($10 if motor) |
| 4 (MSR) | MSR |
| 5 (FIFO) | next result byte (0 if none). When the result list becomes empty: MSR := (MSR AND NOT $40) OR $80, irq cleared, line cleared. |
| 8 (board media ID) | drive 0 not selected → 4; else 720 KB → 3, 1.44 MB → 2, 2.88 MB → 1, none → 0 |
| other | 0 |

**Write:**
| Off | Effect |
|---|---|
| 2 (DOR) | changed := old XOR value; DOR := value. If bit 2 (/RESET) changed: cancel (3.4); if bit 2 now set, start polling (3.4). If bits 7–4 changed and drive 0 is selected (after the write): motor := bit 4. |
| 4 (DSR) | bit 7 (software reset): cancel, then start polling. |
| 5 (FIFO) | command byte collection (3.5). May throw. |
| 7 (CCR) | data rate := value AND 3. |
| 8 (board control) | hasDMA := bit 6; bit 5 → reset (3.4); bit 7 and drive 0 selected → eject. Applied in that order. |
| other | ignored |

### 3.4 Reset helpers

- acknowledge: irq := false; clear the line.
- cancel: acknowledge; drop the collected command, parameters and results; work idle;
  deadline nil; MSR &= NOT $4F; ST0–ST2 := 0.
- start polling(now): MSR := $80; work := poll; deadline := now + 1,000,000.
- reset(interrupts): cancel; DOR := 0; motor off; present cylinder := 0. (Media, cylinder,
  data rate, implied seek and hasDMA are kept.)
- raise interrupt: work idle; deadline nil; irq := true; MSR := $C0 if results pending else
  $80; set the line.
- transfer result: results := [ST0 OR (head << 2), ST1, ST2, cylinder, head, sector,
  (2 if media present else 0)].
- reply at t: transfer result; work := interrupt; deadline := t.

### 3.5 Command collection (FIFO write)

MSR |= $80. If no command is being collected: this byte is the command, parameters cleared.
Otherwise append it to the parameters. Parameter count by opcode AND $1F:

| Count | Opcodes (AND $1F) |
|---|---|
| 1 | 4, 7, 10, 18 |
| 2 | 3, 15 |
| 3 | 19 |
| 5 | 13 |
| 8 | 2, 5, 6, 9, 12, 17, 22, 25, 29 |
| 0 | all others |

When the parameter count is reached: clear the collected command and execute (3.6).

### 3.6 Execute (opcode AND $1F)

- **5 WRITE DATA, 6 READ DATA, 13 FORMAT TRACK**: begin transfer (3.7).
- **10 READ ID**: drive check (3.7.1); head := param0 bit 2; ST0–2 := 0; validate media for
  reading (3.7.2); reply at now + sector time (results report current C/H/R).
- **7 RECALIBRATE / 15 SEEK**:
  - SEEK with opcode bit 7 (relative seek): throw `command(opcode)`.
  - RECALIBRATE with param0 drive bits ≠ 0: do nothing at all (no interrupt). **[compat]**
  - target := 0 (recalibrate) or param1 (seek). ST0 := $20, ST1 := ST2 := 0, delay 0.
  - If param0 drive bits = 0: recalibrate sets MSR bit 0 (drive 0 busy); seek sets head :=
    param0 bit 2; delay := seek(target).
  - present cylinder := target; work := interrupt; deadline := now + delay.
- **8 SENSE INTERRUPT STATUS**: acknowledge; results := [ST0, present cylinder]; MSR |= $C0.
- **3 SPECIFY**: step rate := param0 bits 7–4 (initially 0; kept across resets). The other
  fields have no effect.
- **18 PERPENDICULAR MODE**: no effect.
- **19 CONFIGURE**: param2 (pretrack) ≠ 0 → throw `pretrack(param2)`. implied seek := param1
  bit 6. If param1 bit 4 (polling disabled) and work is poll: work idle, deadline nil.
- **2, 4, 9, 12, 14, 16, 17, 20, 22, 25, 29**: throw `command(opcode)`.
- **anything else (invalid)**: ST0 := $80; results := [$80]; work := interrupt; deadline :=
  now + 1,000.

seek(target): distance = |target − cylinder|; cylinder := target; ST0 |= $20; return
distance × step time. Step time is the controller's programmed step interval (82077-family
data sheets, SPECIFY command): (16 − step rate) ms at 500 kbit/s and in inverse proportion to
the selected data rate, i.e. (16 − step rate) × 500,000 ÷ kbit/s µs with data-rate codes
0 → 500, 1 → 300, 2 → 250, 3 → 1,000 (integer arithmetic, multiply first). **[compat]** no
head-settling time is added.

### 3.7 Begin transfer

#### 3.7.1 Drive check
If param0 AND 3 ≠ 0 (not drive 0): side := param0 bit 2; ST0 := $40 | side << 2 | drive;
ST1 := 4; ST2 := 0; results := [ST0, ST1, ST2, 0, side, 0, 0]; work := interrupt; deadline :=
now + 1,000; abort the command.

#### 3.7.2 Validate media (writing flag)
If the required data rate ≠ the CCR rate (always true without media): fail(4). If writing and
the media is not present-and-writable: fail(2).

#### 3.7.3 Sequence
1. Drive check. ST0–2 := 0. head := param0 bit 2. delay := 0.
2. FORMAT (params: drive/head, N, SC, GPL, D): sector := 1; count := SC; fill := D. If N ≠ 2,
   count = 0 or count > sectors per track: fail(4).
3. READ/WRITE (params: drive/head, C, H, R, N, EOT, GPL, DTL): if implied seek, delay :=
   seek(C). sector := R; count := EOT − R + 1; fill 0. If cylinder ≠ C or head ≠ H:
   fail(0, $10) (wrong cylinder). If N ≠ 2, R = 0 or count ≤ 0: fail(4).
4. Validate media (writing = not READ).
5. If ST0 has $40: reply at now (format) or now + delay + sector time (read/write).
   Otherwise work := transfer(operation, count, fill); deadline := now + delay + sector time.

### 3.8 event(now, dma, ram, interrupts)

deadline := nil. If work is idle: return. If poll or interrupt: raise interrupt (3.4).
Otherwise (transfer):

- sector offset: if sector > sectors per track: fail($80) (end of cylinder). If sector = 0,
  cylinder ≥ 80 or no media: fail(4). If ST0 has $40 → none; else
  ((cylinder × 2 + head) × sectors per track + sector − 1) × 512.
- completed sector: sector += 1; remaining −= 1; if remaining = 0 and not format: ST0 := $40,
  ST1 |= $80 (the guest-visible end-of-cylinder completion convention). **[compat]**
- "finish with error": transfer result, raise interrupt, return.

READ:
1. If the buffer is empty: offset (none → finish with error); read 512 bytes from media (nil
   → fail(4), finish with error); buffer := data, position 0; completed sector.
2. before := position. If hasDMA: floppyToMemory with a source that yields buffer bytes from
   position until exhausted.
3. Position unchanged (no DMA, or DMA took nothing): fail($10) (overrun), finish with error.
4. Buffer fully consumed: empty it.

WRITE / FORMAT, buffer shorter than the unit (512 / 4):
1. before := buffer length. If hasDMA: floppyFromMemory with an acceptor that appends while
   the buffer is short.
2. Nothing appended: fail($10), finish with error.

WRITE / FORMAT, buffer full:
1. FORMAT: ID = (C, H, R, N) from the buffer; sector := R; if C ≠ cylinder, H ≠ head or N ≠ 2:
   fail(4).
2. Offset (none → finish with error).
3. Write 512 bytes (FORMAT: 512 copies of the fill byte; WRITE: the buffer) at the offset; on
   failure fail(2 if media read-only else 4), finish with error.
4. Completed sector; empty the buffer.

Then: if remaining = 0 and the buffer is empty: transfer result; raise interrupt. Otherwise
store the transfer; deadline := now + sector time.

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `mediaLifecycle` | Wrong-size image rejected; 1.44 MB accepted and media ID reads 2; reset keeps media; eject removes it. |
| `scheduledResetInterrupt` | Setting DOR bit 2 schedules the poll interrupt at 1,000,000 µs; the event raises the line; reset clears it. |

Board-level DMA/floppy tests live in MacXT. A clean-room team should cover every command of
3.6 and every branch of 3.8.

## Part 5 — Not modelled
Drives 1–3, relative seek, SENSE DRIVE STATUS, VERIFY, SCAN, READ TRACK, DUMPREG, LOCK,
VERSION and other unsupported opcodes (throw), write precompensation, PIO (non-DMA) data
transfer, the drive's index pulse, real head-settle/motor timing.

---

## Part 6 — `DrivelessFloppy`: the controller with no drive

Added when MacXTCore was reorganised. Before, this was state and code inside the
application's board (`BoardRegisters` fields and the private `FloppyRegisters` of
`BoardRegisterIO.swift`, MacXT HEAD c0e424b, specified in the application's
`CLEANROOM_SPEC.md` 3.4.10, 3.5.2 and 3.5.3, text now in MacXTMachine's `CLEANROOM_SPEC.md`
under the same numbers). Behaviour is unchanged; what is new is that it
is a type of this module with its own error. `Floppy` (Parts 2–5) is the controller of a
machine that has a floppy drive; a machine built without one has this instead, and the ROM
and the kernel find that out through it.

### 6.1 What is from the data sheet and what is not

| Subject | Source |
|---|---|
| Register numbers: SRA 0, SRB 1, DOR 2, MSR (read) and DSR (write) 4, FIFO 5, DIR (read) and CCR (write) 7; 3 and 6 are not part of this subset | Intel 82077AA data sheet (290410-001), register descriptions. |
| DOR bit 2 is the reset, active low; DSR bit 7 is the software reset; MSR bit $80 is RQM and $40 is DIO; SRA bit $80 is the interrupt pending | The same. |
| SPECIFY ($03) takes two more bytes, PERPENDICULAR MODE ($12) one, CONFIGURE ($13) three; bit $10 of CONFIGURE's second parameter (POLL) turns drive polling off; its third is the write-precompensation start track | The same, command descriptions. |
| A reset is followed by a polling interrupt | The same; that it comes exactly 1,000,000 µs later is **[compat]**, as in `Floppy` (3.4). |
| Register 8, the board's byte beside the controller: reads $04 with no drive; bit $20 written resets the controller | NeXT's, in no manual the project holds. **[compat]** |
| The constant values of SRA and SRB, DOR reading only its low four bits, the FIFO reading 0 and taking the interrupt, what is refused | **[compat]**: what the NeXT ROMs, NeXTSTEP 3.3 and OPENSTEP 4.2 rely on. |

### 6.2 Public interface (must match exactly)

`public struct DrivelessFloppy`

| Member | Behaviour |
|---|---|
| `enum Unsupported: Error, Equatable, CustomStringConvertible` | `register(UInt32)` → "Unimplemented floppy register N with no drive" (decimal); `command(UInt8)` → "Unimplemented floppy command $XX with no drive" (2 uppercase hex digits); `pretrack(UInt8)` → "Unimplemented floppy write precompensation track N" (decimal). |
| `static let interrupt: UInt32 = 0x80` | The board's floppy interrupt bit, the same as `Floppy.interrupt`. |
| `static let pollDelay: UInt64 = 1_000_000` | Microseconds from a reset to the polling interrupt. |
| `public internal(set) var deadline: UInt64?` | When the polling interrupt is due; nil = none. |
| `public private(set) var pending: Bool` | The interrupt has been raised and not taken. |
| `init()` | Main status 0, DOR 0, no deadline, nothing pending, no command being collected. |
| `mutating func read(_ offset: UInt32, interrupts: inout UInt32) throws -> UInt8` | 6.3. |
| `mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws` | 6.4, 6.5. |
| `mutating func event(now: UInt64, interrupts: inout UInt32)` | 6.6. |
| `mutating func reset(interrupts: inout UInt32)` | 6.6. |

`interrupts` is the consumer's interrupt-status word; only bit $80 of it is ever changed.
"Take the interrupt" below = pending := false and clear bit $80.

### 6.3 Reads

| Offset | Value |
|---|---|
| 0 (SRA) | $82 if pending, else $02 |
| 1 (SRB) | $C0 |
| 2 (DOR) | DOR AND $0F |
| 4 (MSR) | main status |
| 5 (FIFO) | 0; main status := $80; take the interrupt. (There is no result phase.) |
| 7 (DIR) | 0 |
| 8 (board) | $04: no drive |
| any other | throws `register(offset)`; nothing changes |

### 6.4 Writes

| Offset | Effect |
|---|---|
| 2 (DOR) | DOR := value. If bit 2 did not change, nothing more. If it changed: abandon (6.6); if it is now set, deadline := now + 1,000,000 and main status := (status AND NOT $40) OR $80; if it is now clear, deadline := nil. |
| 4 (DSR) | Bit 7 clear: nothing. Bit 7 set: abandon; main status := (status AND NOT $40) OR $80; deadline := now + 1,000,000. |
| 5 (FIFO) | The byte is given to the command collector (6.5). If that throws, nothing more; otherwise main status |= $80. |
| 7 (CCR) | Ignored. |
| 8 (board) | Bit $20 set: `reset` (6.6). Other bits ignored. |
| any other (0, 1, 3, 6, above 8) | throws `register(offset)`; nothing changes |

### 6.5 The command collector **[compat]**
A FIFO byte is, in this order:

1. If PERPENDICULAR MODE's parameter is awaited: that parameter; discarded.
2. Else if SPECIFY parameters are awaited (2 at first): one of them; discarded.
3. Else if CONFIGURE's parameters are being collected: the next one. If it would be the
   third and is not 0, throw `pretrack(value)` and collect nothing (the same parameter can be
   written again). Otherwise keep it; with the third, the command ends: if the second
   parameter has bit $10, deadline := nil (no polling interrupt will come from the reset
   already made; a later reset polls again).
4. Else a command: $03 → await two SPECIFY parameters; $12 → await one PERPENDICULAR MODE
   parameter; $13 → collect three CONFIGURE parameters; anything else throws
   `command(value)`.

No command has a result phase and none raises or takes the interrupt.

### 6.6 The polling interrupt, abandon and reset
- `event(now, interrupts)`: if a deadline is set and now ≥ deadline: deadline := nil; main
  status := (status AND $F0) OR $80; pending := true; set bit $80. Otherwise nothing. One
  reset gives one interrupt.
- abandon: forget a command being collected (all three kinds); take the interrupt.
- `reset(interrupts)`: abandon; DOR := 0; deadline := nil. The main status is kept.

### 6.7 How MacXT uses it (`BoardRegisters`, `BoardRegisterIO`)
A board always has one `DrivelessFloppy` and uses it when it has no `Floppy`. The address
decode is the one of `Floppy` (the offset is the address minus $02000000, masked with
$1E12F, minus $14100, for results 0–8), and so is the board's answer to offsets 3 and 6 on
reads, which never reach this type. Writes pass the board's microsecond count as `now`. An
`Unsupported` thrown here stops the machine as an unmapped access at the address used. The
board folds `deadline` into the time of its next event and calls `event` when its count has
reached it. A board reset calls `reset`.

### 6.8 Tests (`Tests/Intel82077Tests/DrivelessFloppyTests.swift`)

| Test | Behaviour pinned |
|---|---|
| `coldRegistersSayThereIsNoDrive` | The seven readable registers of a new controller; the FIFO read leaves main status $80. |
| `registersTheSubsetHasNotAreRefused` | Reads and writes of 3, 6, 9 and $100, writes of 0 and 1 throw `register`; CCR and a board byte without bit $20 change nothing; the three descriptions. |
| `releasingTheResetBringsThePollingInterruptASecondLater` | DOR bit 2 rising at 500 gives deadline 1,000,500; no restart without an edge; the event one microsecond early does nothing; at the deadline SRA $82 and main status $80; once only; the FIFO read takes it; bit 2 falling withdraws a poll. |
| `softwareResetPollsAgainAndTakesAPendingInterrupt` | DSR without bit 7 does nothing; with it, the interrupt is taken and a new poll is due a second later. |
| `specifyAndPerpendicularModeSwallowTheirParameters` | $03 with two bytes and $12 with one; five other bytes each throw `command`. |
| `configureCanTurnThePollOff` | Second parameter $57 or $10 cancels the poll, $47 or $00 does not, only with the third byte; the next byte is a command; a later reset polls again. |
| `configureRefusesAPrecompensationTrackAndCanBeRetried` | Third parameter 1 throws `pretrack(1)` and the command stays open; 0 then completes it. |
| `everyResetDiscardsAHalfGivenCommand` | DOR bit 2, DSR bit 7, the board byte and `reset` each discard a partial CONFIGURE, SPECIFY or PERPENDICULAR MODE. |
| `boardResetKeepsOnlyTheMainStatus` | After the board byte with bit $20: no interrupt, no deadline, DOR 0, main status still $80. |

Through a machine's bus the same is pinned by the application's `FloppyTests`,
`FloppyConfigureTests`, `FloppySpecifyTests` and `FloppyPerpendicularTests`.

### 6.9 Not modelled
Every command but the three named, any result phase, SENSE INTERRUPT STATUS (the interrupt
is taken by reading the FIFO), the fields of SPECIFY, PERPENDICULAR MODE and CONFIGURE
other than POLL, and DIO in the main status.
