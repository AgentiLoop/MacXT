# Intel82077 — Clean Room II specification

| | |
|---|---|
| Module | `Intel82077` (target in `Packages/MacXTChips/Package.swift`, sources in `Floppy/Sources/Intel82077/`) |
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

The Intel 82077 is a PC-style floppy disk controller (µPD765 command set with extensions).
The CPU talks to it through a few byte registers: a digital output register (drive select,
motor enables, reset), a main status register that says whether the chip wants a byte or has
one, a data FIFO through which commands, their parameter bytes and their result bytes pass,
and a data-rate register. Commands such as SEEK, RECALIBRATE, READ DATA, WRITE DATA and
FORMAT TRACK run for a while and end with an interrupt; the host then reads seven result
bytes (status registers ST0–ST2 and the cylinder/head/sector/size reached) or, after a seek,
asks with SENSE INTERRUPT STATUS. Sector data moves by DMA.

NeXT machines with a floppy drive have one 3.5" drive on this controller, plus a board
control byte next to it (DMA enable, controller reset, eject) and a media-ID byte that tells
the kind of disk inserted. The emulator models drive 0 only, backed by a disk image of
720 KB, 1.44 MB or 2.88 MB (80 cylinders, 2 heads, 512-byte sectors, 9/18/36 sectors per
track).

Time is supplied by the host: every write that can start timed work gets `now` in
microseconds; the chip publishes the time of its next event in `deadline`, and the host calls
`event` once that time has come. Data goes through the `FloppyDMA` protocol.

## 3. Public interface (fixed)

```swift
import EmulatorMedia
import Foundation

public protocol FloppyDMA {
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws
}

public struct Floppy {
    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        case command(UInt8)
        case pretrack(UInt8)
        public var description: String
    }
    public enum ImageError: Error, CustomStringConvertible {
        case size(Int)
        public var description: String
    }

    public static let interrupt: UInt32 = 0x80
    public static let sizes = [737_280, 1_474_560, 2_949_120]

    public var hasMedia: Bool { get }
    public private(set) var hasDMA = false
    public private(set) var deadline: UInt64?

    public init()
    public mutating func insert(_ disk: Media) throws
    public mutating func eject()
    public mutating func read(_ offset: UInt32, interrupts: inout UInt32) -> UInt8
    public mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws
    public mutating func reset(interrupts: inout UInt32)
    public mutating func event<DMA: FloppyDMA>(now: UInt64, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws
}
```

Description texts, byte-exact:
- `command(c)`: `Unimplemented floppy command $` + `c` as exactly two uppercase hex digits
  (`$0E`, `$8F`).
- `pretrack(t)`: `Unimplemented floppy write precompensation track ` + `t` in decimal.
- `size(n)`: `A floppy disk image is 737,280, 1,474,560 or 2,949,120 bytes long, not ` + `n`
  in decimal with commas between groups of three digits and a leading `-` if negative
  (`1`, `1,234,567`, `-1,000`).

`interrupts` is the host's interrupt-status word; the chip only sets or clears `interrupt`.

`Media` is the `EmulatorMedia` block store (`byteCount`, `isWritable`, `read(range) -> Data?`,
`write(bytes, at:) -> Bool`).

## 4. Programming model

### 4.1 The disk

| Image bytes | Sectors per track | Required data rate code | Media ID | Sector time (µs) |
|---|---|---|---|---|
| 737 280 | 9 | 2 | 3 | 22 222 |
| 1 474 560 | 18 | 0 | 2 | 11 111 |
| 2 949 120 | 36 | 3 | 1 | 5 555 |
| none | 0 | — (never matches) | 0 | 1 000 |

The sector time is one revolution (200 000 µs at 300 rpm) divided by the sectors per track,
rounded down; it stands for all rotational latency **[compat]**.

- `insert`: a medium whose size is not in `sizes` → throws `size(byteCount)` and changes
  nothing. Otherwise it is installed, the motor turns off, and the head position (cylinder,
  head, sector) returns to 0. Pending work and interrupts are untouched.
- `eject`: no medium; motor off.
- `hasMedia`: a medium is installed.
- The medium is write-protected when `isWritable` is false (any `Media(data:)`).

### 4.2 Registers

Offsets are as the board decodes them (0–8).

**Reading**

| Offset | Value |
|---|---|
| 0 | $80 while the interrupt is pending, plus $02 unless drive 0 is selected and holds a write-protected disk |
| 1 | $C0 |
| 2 | digital output register bits 0–3, plus $10 while the motor runs |
| 4 | main status (4.3) |
| 5 | next result byte (4.3) |
| 8 | drive 0 selected: the media ID (table 4.1); otherwise 4 |
| others | 0 |

"Drive 0 selected" means digital output register bits 0–1 are 0.

**Writing**

| Offset | Effect |
|---|---|
| 2 | Digital output register. If bit 2 (reset, active low) changes: abandon everything (4.4); if it is now 1, start the reset poll (4.4). If any of bits 4–7 changed and drive 0 is selected afterwards, the motor follows bit 4. |
| 4 | Data-rate select: bit 7 abandons everything and starts the reset poll; other bits ignored. |
| 5 | One command or parameter byte (4.5). May throw. |
| 7 | Data-rate code := value & 3 (codes 0 = 500, 1 = 300, 2 = 250, 3 = 1000 kbit/s). |
| 8 | Board control: `hasDMA` := bit 6; then bit 5 performs `reset`; then bit 7 ejects the disk if drive 0 is selected. |
| others | ignored |

### 4.3 Main status and results

The main status register is 0 at power-on. Bit 7 (ready) is set by every byte written to
offset 5. When an interrupt is raised the register becomes $C0 if result bytes are waiting,
else $80 (this also clears bit 0). SENSE INTERRUPT STATUS ORs in $C0. RECALIBRATE of drive 0
sets bit 0 (drive 0 busy) until its interrupt.

Reading offset 5 removes and returns the first result byte (0 if there are none). When this
leaves no result bytes, the main status loses bit 6 and gains bit 7, and the interrupt is
acknowledged (pending flag and line cleared).

The standard seven-byte result is: ST0 with the current head in bit 2, ST1, ST2, cylinder
(low 8 bits), head, sector (low 8 bits), and 2 if a medium is present else 0.

### 4.4 Abandon, poll, interrupt, reset

**Abandon everything**: acknowledge the interrupt; forget a partly received command, its
parameters and any result bytes; stop all pending work; no deadline; main status loses bits
6 and 0–3; ST0–ST2 become 0.

**Reset poll**: main status becomes $80 and an interrupt (with no result bytes) is scheduled
1 000 000 µs after `now`.

**Raising the interrupt** (when scheduled work comes due): the deadline clears, the
pending flag and the line are set, and the main status is set as in 4.3.

**`reset(interrupts:)`**: abandon everything; digital output register 0; motor off; the
cylinder reported by SENSE INTERRUPT STATUS becomes 0. It does not start the reset poll.
Kept: disk, head position, data rate, step rate, implied-seek setting, `hasDMA`.

**Power-on**: everything 0 / off / empty, no medium, no deadline.

### 4.5 Receiving commands

A byte written while no command is being received is a command byte. Its low five bits select
the command and fix how many parameter bytes follow:

| Parameter bytes | Commands (low 5 bits) |
|---|---|
| 0 | 8 and every code not listed below |
| 1 | 4, 7, 10, 18 |
| 2 | 3, 15 |
| 3 | 19 |
| 5 | 13 |
| 8 | 2, 5, 6, 9, 12, 17, 22, 25, 29 |

When the last parameter (or a parameterless command byte) arrives, the command runs and the
next byte starts a new command, whether the command succeeded or threw. Parameters are called
P0, P1, … below. In P0, bits 0–1 are the drive and bit 2 the head. Bits 5–7 of the command
byte (multi-track, MFM, skip) are ignored except for SEEK's bit 7.

### 4.6 Commands

| Code | Command | Behaviour |
|---|---|---|
| 3 | SPECIFY | step rate := P0 bits 4–7 (P1 ignored) |
| 7 | RECALIBRATE | see 4.7 |
| 8 | SENSE INTERRUPT STATUS | acknowledge the interrupt; results := current ST0, then the last commanded seek cylinder; main status ORs $C0. ST0 is not cleared, so asking twice gives the same answer |
| 10 | READ ID | drive check (4.8); head := P0 bit 2; ST0–ST2 := 0; media check (4.8, reading); the seven-byte result (current cylinder/head/sector) is posted and the interrupt scheduled one sector time later |
| 15 | SEEK | with command bit 7 (relative seek) → throws `command`; else 4.7 |
| 18 | PERPENDICULAR MODE | no effect |
| 19 | CONFIGURE | P2 ≠ 0 → throws `pretrack(P2)`; implied seek := P1 bit 6; if P1 bit 4 (no polling) and the reset poll is pending, it is cancelled (no deadline) |
| 5, 6, 13 | WRITE DATA, READ DATA, FORMAT TRACK | 4.9 |
| 2, 4, 9, 12, 14, 16, 17, 20, 22, 25, 29 | (read track, sense drive status, write deleted, read deleted, dump registers, version, verify, lock, …) | throw `command(byte)` with the full command byte |
| others | invalid | ST0 := $80; results := [$80] (readable at once); interrupt scheduled 1 000 µs later |

### 4.7 Head movement

**Step time.** Moving one cylinder takes (16 − step rate) ms at 500 kbit/s, scaled inversely
with the data rate: (16 − step rate) × 500 000 ÷ kbit/s µs, integer, multiply first. No settle
time is added **[compat]**. A seek over d cylinders takes d step times and leaves the
cylinder at the target and ST0 bit 5 (seek end) set.

**SEEK (target P1)** and **RECALIBRATE (target 0)**:
- RECALIBRATE naming a drive other than 0 does nothing at all: no status change, no
  interrupt **[compat]**.
- ST0 := $20, ST1 := ST2 := 0.
- For drive 0: RECALIBRATE sets main status bit 0; SEEK sets the head from P0 bit 2; the heads
  move (delay = seek time). For SEEK to another drive the heads do not move and the delay is 0.
- The cylinder reported by SENSE INTERRUPT STATUS becomes the target at once.
- The interrupt is scheduled at `now` + delay (no result bytes).

### 4.8 Checks used by data commands

**Drive check**: if P0 names a drive other than 0, the command ends with ST0 = $40 | head
bit (P0 bit 2) << 2 | drive, ST1 = $04, ST2 = 0, results [ST0, $04, 0, 0, head, 0, 0], and the
interrupt 1 000 µs later.

"Fail with bits" below means: ST0 gets $40 (abnormal termination) and the given bits are ORed
into ST1/ST2.

**Media check**: if the data-rate code does not equal the disk's required code (always the
case with no disk), fail with ST1 $04. For writing and formatting, if there is no writable
disk, also fail with ST1 $02.

### 4.9 READ DATA, WRITE DATA, FORMAT TRACK

**Start.** Drive check; ST0–ST2 := 0; head := P0 bit 2.

- READ / WRITE (P1 = C, P2 = H, P3 = R, P4 = N, P5 = EOT; P6, P7 ignored): if implied seek is
  on, seek to C first (delay, and ST0 bit 5). Sector := R; sectors to do := EOT − R + 1. If
  the cylinder ≠ C or head ≠ H, fail with ST2 $10 (wrong cylinder). If N ≠ 2, R = 0 or nothing
  to do, fail with ST1 $04.
- FORMAT (P1 = N, P2 = sectors, P3 gap ignored, P4 = fill byte): sector := 1. If N ≠ 2,
  sectors = 0, or sectors > sectors per track, fail with ST1 $04.
- Media check.

If anything failed, the seven-byte result is posted and the interrupt scheduled: at `now` for
FORMAT, at `now` + seek delay + one sector time for READ/WRITE. Otherwise the transfer is
scheduled at `now` + delay + one sector time.

**Each transfer event** does one slice of work, then either schedules the next slice one
sector time later or, when the transfer is finished or has failed, posts the seven-byte result
and raises the interrupt.

Locating a sector: a sector number above the sectors per track fails with ST1 $80 (end of
cylinder); sector 0, cylinder ≥ 80 or no disk fails with ST1 $04. Otherwise the byte offset
is ((cylinder × 2 + head) × sectors per track + sector − 1) × 512.

Finishing a sector: the sector number goes up by one and one fewer remains. For READ and
WRITE, when none remain, ST0 becomes exactly $40 and ST1 gains $80 — the "end of cylinder"
ending the NeXT driver expects when no terminal count is given **[compat]**. FORMAT ends with
ST0 = 0 (plus head bit in the result).

READ slices:
1. If no sector is buffered: locate it (failure ends the transfer), read 512 bytes from the
   disk (a read failure fails with ST1 $04), finish the sector.
2. If `hasDMA`, call `floppyToMemory` with a byte source that yields the buffered bytes from
   where the last slice stopped and then nil.
3. If not a single byte was taken (no DMA, or the DMA took none), fail with ST1 $10 (overrun)
   and end.
4. When the whole sector has been taken, the buffer empties. The transfer is finished when no
   sectors remain and nothing is buffered.

WRITE / FORMAT slices alternate between gathering and storing:
- Gathering (buffer shorter than 512 bytes for WRITE, 4 bytes — one sector ID — for FORMAT):
  if `hasDMA`, call `floppyFromMemory` with an acceptor that takes bytes until the buffer is
  full and then refuses. If nothing was gathered, fail with ST1 $10 and end. Gathering is a
  slice of its own even when it fills the buffer.
- Storing (buffer full): for FORMAT the ID bytes are (C, H, R, N); sector := R; C ≠ cylinder,
  H ≠ head or N ≠ 2 fails with ST1 $04. Locate the sector (failure ends). Write 512 bytes —
  the buffer for WRITE, 512 fill bytes for FORMAT; a refused write fails with ST1 $02 if the
  disk is write-protected, else $04, and ends. Finish the sector and empty the buffer. The
  transfer is finished when no sectors remain.

`event(now:)` clears the deadline first; with no work pending it does nothing; a pending poll
or scheduled interrupt raises the interrupt; a transfer runs one slice as above. Errors thrown
by the DMA propagate.

## 5. How MacXT uses it

`BoardRegisters` holds a `Floppy` only when the machine has a floppy drive. The bus decoder
maps $02014000…$02015FFF: the address minus $02000000, masked with $1E12F, must fall in
$14100…$14108, and the excess is the offset passed to `read`/`write`. On reads the board first
answers offsets 3 and 6 itself with model identity bytes; everything else goes to the chip with
the board interrupt word, and writes pass the board microsecond counter as `now`. The board
calls `event` whenever its counter has reached `deadline` (and folds `deadline` into its
next-event time), passing the `DMAController` (which conforms to `FloppyDMA` through its SCSI
channel) and main memory. Inserting and ejecting go through `insert`/`eject`; `hasMedia`
drives the UI; `Floppy.sizes` lists the blank-disk sizes offered. A board reset calls
`reset(interrupts:)`. The floppy interrupt bit on the board is `Floppy.interrupt` ($80).

## 6. Test vectors

All verified against the checkpoint build. "R" = result bytes read from offset 5 while main
status bit 6 is set; "regs" = offsets 0, 1, 2, 3, 4, 6, 7, 8. The mock DMA takes or gives
every byte offered unless a per-call limit is stated.

| # | Steps | Expected |
|---|---|---|
| 1 | `size(1)`, `size(1_234_567)`, `size(-1000)` descriptions | end in `not 1`, `not 1,234,567`, `not -1,000` |
| 2 | `command(0x0E)`, `pretrack(255)`; `sizes`; `interrupt` | `…command $0E`, `…precompensation track 255`; [737280, 1474560, 2949120]; $80 |
| 3 | `init()`: regs; `hasMedia`, `hasDMA`, `deadline` | `02 C0 00 00 00 00 00 00`; false, false, nil |
| 4 | DOR ← $04 at 0; `event` at 1 000 000; SENSE INTERRUPT; R | deadline 1 000 000; then offset 0 = $82, main status $80, line set; after SENSE line clear, main status $C0, R = `00 00`, then main status $80 |
| 5 | 1.44 MB disk, DOR ← $1C, board ← $40: regs, `hasDMA`; CONFIGURE `13 00 10 00` | `00 C0 1C 00 80 00 00 02`, true, poll deadline 1 000 000; deadline nil after CONFIGURE |
| 6 | SEEK `0F 00 03` at 10; SENSE right away; after the event SENSE again | deadline 48 010; R = `20 03` both times |
| 7 | SPECIFY `03 A0 02`; SEEK to 0 at 100; rate code 1, SEEK to 2 at 0 | deadline 18 100; deadline 20 000 |
| 8 | rate 0; RECALIBRATE `07 00` at 0 (from cylinder 2); main status; after event; SENSE | deadline 12 000, main status $81; $80; R = `20 00` |
| 9 | RECALIBRATE `07 01`; SEEK `0F 01 07` then event and SENSE | nothing scheduled, main status $80; deadline 0, R = `20 07` |
| 10 | disk byte = sector index; READ `46 00 00 00 01 02 02 1B FF` at 0; run events | deadline 11 111; events at 11 111 and 22 222; 1024 bytes, first of each sector `00`, `01`; line set; R = `40 80 00 00 00 03 02` |
| 11 | READ sector 5 only, DMA limited to 300 bytes per call | events 11 111, 22 222; 512 bytes starting `04`; R = `40 80 00 00 00 06 02` |
| 12 | rate code 1, READ C0 H0 R1 | one event at 11 111; R = `40 04 00 00 00 01 02` |
| 13 | READ with P0 = 4 (head 1) and H = 0 | R = `44 00 10 00 01 01 02` |
| 14 | READ with P0 = 5 (drive 1, head 1) | event at 1 000; R = `45 04 00 00 01 00 00` |
| 15 | READ with N = 3; with R = 3, EOT = 2; with R = EOT = 19 | `40 04 00 00 00 01 02`; `40 04 00 00 00 03 02`; `40 80 00 00 00 13 02` |
| 16 | command $00 at 5: deadline, main status; after event | 1 005, $80; main status $C0, R = `80` |
| 17 | WRITE `05 00 00 00 01 02 01 1B FF` on the read-only disk; offset 0 | R = `40 02 00 00 00 01 02`; offset 0 = $00 |
| 18 | board ← $00 (no DMA), READ sector 1 | one event; DMA never called; R = `40 90 00 00 00 02 02` |
| 19 | READ ID `0A 04` | event at 11 111; R = `04 00 00 00 01 02 02` |
| 20 | CONFIGURE `13 00 40 00` (implied seek), READ `06 00 05 00 01 02 01 1B FF` at 1000 with step rate $A | deadline 42 111; data from cylinder 5 sector 1 (byte $B4); R = `40 80 00 05 00 02 02` |
| 21 | implied seek off, READ C = 0 while at cylinder 5 | R = `40 00 10 05 00 01 02` |
| 22 | writable 720 KB file, DOR $1C, board $40, rate 2: regs; WRITE `C5 04 00 01 08 02 09 1B FF`, DMA gives bytes n×7 | `02 C0 1C 00 80 00 00 03`; events 22 222, 44 444, 66 666, 88 888; R = `44 80 00 00 01 0A 02`; file at 8192 and 8704 starts `00 07 0E 15` |
| 23 | FORMAT `4D 00 02 02 54 E5`, DMA gives IDs `00 00 01 02 00 00 02 02` | 4 events; R = `00 00 00 00 00 03 02`; sectors 1–2 filled with $E5, sector 3 untouched |
| 24 | FORMAT 1 sector, ID `00 01 01 02` (wrong head) | events 22 222, 44 444; R = `40 04 00 00 00 01 02` |
| 25 | FORMAT with 10 sectors on 720 KB at 0 | deadline 0; R = `40 04 00 00 00 01 02` |
| 26 | board ← $C0 with drive 0 selected | `hasMedia` false; offset 2 reads $0C (motor off) |
| 27 | DOR ← $01, insert 720 KB; regs; board ← $80 | `02 C0 01 00 80 00 00 04`; disk stays (drive 1 selected) |
| 28 | SEEK to 4 pending, board ← $20, SENSE | regs `00 C0 00 00 C0 00 00 03`; R = `00 00`; deadline nil |
| 29 | DSR ← $80 at 50 | deadline 1 000 050; main status $80 |
| 30 | 2.88 MB disk, rate 3, READ at 0; media ID | deadline 5 555; $01 |
| 31 | no disk: READ at 0 | event at 1 000; R = `40 04 00 00 00 01 00` |
| 32 | command $0E; `8F 00 01`; `04 00` | throw `command $0E`, `command $8F`, `command $04` |

## 7. Not modelled

Drives 1–3 (only answered as "not ready"), relative seek, SENSE DRIVE STATUS, VERIFY, SCAN,
READ TRACK, deleted-data commands, DUMPREG, VERSION, LOCK, write precompensation, FIFO
threshold and the other CONFIGURE fields, PIO (non-DMA) data transfer, terminal count, the
index pulse, head-settle and motor spin-up time, CRC errors, multi-track continuation onto the
other head, gap lengths and data length (DTL).

## 8. Addendum: the controller with no drive (`DrivelessFloppy`)

Not part of the checkpoint this document was taken from: `DrivelessFloppy` joined the module
from the application (MacXT c0e424b) when MacXTCore was reorganised. Sections 1–7 are
unchanged by it. An implementer of `DrivelessFloppy` works from this section alone, under the
rules of section 1; its test vectors are the acceptance test.

**What it is.** A machine built without a floppy drive still has the 82077 on its board. The
boot ROM and the kernel probe it: they read its status registers and the board's byte, release
its reset, wait for the polling interrupt a controller raises after a reset, and may send it
SPECIFY, PERPENDICULAR MODE and CONFIGURE. Nothing else is modelled. From the Intel 82077AA
data sheet (290410-001): the register numbers, DOR bit 2 (reset, active low), DSR bit 7
(software reset), main status bit $80 (RQM), SRA bit $80 (interrupt pending), the parameter
counts of the three commands and CONFIGURE's POLL bit. Everything else here is **[compat]**.

**Interface (fixed).**

```swift
public struct DrivelessFloppy {
    public enum Unsupported: Error, Equatable, CustomStringConvertible {
        case register(UInt32)   // "Unimplemented floppy register N with no drive"
        case command(UInt8)     // "Unimplemented floppy command $XX with no drive"
        case pretrack(UInt8)    // "Unimplemented floppy write precompensation track N"
    }
    public static let interrupt: UInt32 = 0x80
    public static let pollDelay: UInt64 = 1_000_000
    public internal(set) var deadline: UInt64? { get }
    public private(set) var pending: Bool { get }
    public init()
    public mutating func read(_ offset: UInt32, interrupts: inout UInt32) throws -> UInt8
    public mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws
    public mutating func event(now: UInt64, interrupts: inout UInt32)
    public mutating func reset(interrupts: inout UInt32)
}
```

**State.** Main status (0 at first), the output register (0), `pending` (false), `deadline`
(nil), and at most one command being received. Only bit $80 of `interrupts` is ever changed;
"take the interrupt" means `pending` := false and that bit cleared.

**Reads.** 0 → $82 if pending else $02. 1 → $C0. 2 → output AND $0F. 4 → main status.
5 → 0, and main status := $80 and the interrupt is taken. 7 → 0. 8 → $04. Any other offset
throws `register(offset)`.

**Writes.**
- 2: output := value. Only if bit 2 changed: abandon; then, bit 2 set → `deadline` := now +
  1,000,000 and main status := (status AND NOT $40) OR $80; bit 2 clear → `deadline` := nil.
- 4: only if bit 7 is set: abandon; main status := (status AND NOT $40) OR $80; `deadline` :=
  now + 1,000,000.
- 5: a command byte (below); unless it throws, main status |= $80.
- 7: ignored. 8: bit $20 → `reset`; other bits ignored.
- Any other offset throws `register(offset)`.

**Command bytes**, tried in this order: the one awaited parameter of PERPENDICULAR MODE
(dropped); one of the two awaited parameters of SPECIFY (dropped); the next of CONFIGURE's
three parameters, where a third that is not 0 throws `pretrack(value)` without being taken, and
where, once the third is taken, bit $10 of the second sets `deadline` := nil; otherwise a new
command: $03 SPECIFY, $12 PERPENDICULAR MODE, $13 CONFIGURE, anything else throws
`command(value)`.

**Abandon** = no command is being received any more; take the interrupt. **`reset`** =
abandon; output := 0; `deadline` := nil (main status kept). **`event(now)`**: if `deadline`
is set and now ≥ it: `deadline` := nil; main status := (status AND $F0) OR $80; `pending` :=
true; bit $80 set.

**How MacXT uses it.** As section 5 for `Floppy`, on a board without one: the same address
decode, offsets 3 and 6 answered by the board on reads, `now` from the board's microsecond
count, `deadline` folded into the board's next event, `event` called once it is reached,
`reset` on a board reset. `Unsupported` stops the machine as an unmapped access.

**Test vectors** (each starts from `init()`, `interrupts` = 0; R(n) reads offset n, W(n, v, t)
writes v to offset n at time t):

| # | Steps | Expected |
|---|---|---|
| D1 | R(0), R(1), R(2), R(4), R(5), R(7), R(8); then R(4) | $02, $C0, 0, 0, 0, 0, $04; then $80 |
| D2 | R(3); R(6); W(0, $FF, 0); W(3, 0, 0) | each throws `register` of that offset |
| D3 | W(2, $0C, 500); `deadline`; R(2); R(4) | 1 000 500; $0C; $80 |
| D4 | after D3: event(1 000 499); event(1 000 500); R(0); R(4) | nothing; `pending`, bit $80, `deadline` nil; $82; $80 |
| D5 | after D4: R(5); R(0) | 0, interrupt taken; $02 |
| D6 | W(2, 4, 0); W(2, 4, 10); W(2, 0, 20) | `deadline` 1 000 000; unchanged; nil |
| D7 | W(2, 4, 0); event(1 000 000); W(4, $7F, 5); W(4, $80, 1 000 200) | still pending after $7F; then taken, `deadline` 2 000 200 |
| D8 | W(5, $03), W(5, $AF), W(5, $02), W(5, $12), W(5, $80); W(5, $08) | all accepted, main status $80; the last throws `command($08)` |
| D9 | W(2, 4, 0); W(5, $13), W(5, 0), W(5, $57); `deadline`; W(5, 0); `deadline` | 1 000 000; nil |
| D10 | as D9 with $47 for $57 | `deadline` stays 1 000 000 |
| D11 | W(5, $13), W(5, 0), W(5, $10), W(5, 1); W(5, 0); W(5, 0) | throws `pretrack(1)`; accepted; throws `command(0)` |
| D12 | W(5, $13), W(5, 0); then one of W(2, 4, 0), W(4, $80, 0), W(8, $20, 0), `reset`; W(5, 0) | throws `command(0)` each time |
| D13 | W(2, $1C, 0); event(1 000 000); W(8, $E0, 5); R(0), R(2), R(4) | interrupt taken, `deadline` nil; $02, 0, $80 |

**Not modelled.** Every other command, any result phase, SENSE INTERRUPT STATUS (reading the
FIFO takes the interrupt instead), DIO, and every field of the three commands but POLL.
