# Intel82077 — Behavioural Specification (re-derived December 2026)

Subject: the module `Intel82077` of `Packages/MacXTChips`: the Intel 82077 floppy disk
controller of a NeXT board with its one 3.5-inch drive, or with no drive attached, and the
register NeXT's boards put beside the chip.

This document replaces the specification that was taken from the earlier code. Its rules come
from three places, and each rule says which:

- **[manual]** Intel, *82077SL CHMOS Single-Chip Floppy Disk Controller* data sheet, order
  number 290410-001, May 1991 (held; section numbers are the data sheet's). The NeXT boards
  carry an 82077AA; the register set and the commands used here are the same.
- **[NeXT]** NeXT's header `bsd/dev/fd_extern.h` (© 1990 NeXT, on the OPENSTEP 4.2 Developer
  disk): the media codes of the drive.
- **[measured]** what the ROMs and the kernels were seen to do: Part 4.

A rule none of them settles is **[assumed]** and says what was assumed.

Notation: bit 0 is the least significant; `$` marks hexadecimal; times are microseconds.

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/Intel82077/Floppy.swift` | The value type `Floppy`: registers, resets, what a command sets going and what happens when it is due. |
| `Sources/Intel82077/FloppyCommand.swift` | `FloppyCommand`: the ten commands of 3.5 out of their bytes. |
| `Sources/Intel82077/Diskette.swift` | `Density`, `DataRate`, `Diskette` and `Drive`: 3.1. |
| `Sources/Intel82077/Results.swift` | `Outcome`, how a transfer ends, and `ResultBytes` (3.7). |
| `Sources/Intel82077/FloppyDMA.swift` | The protocol `FloppyDMA`. |
| `Tests/Intel82077Tests` | Part 5. |

It depends on `EmulatorMedia` for the disk image. A board with no floppy drive has the same
type, made with `drive: false`; the separate type `DrivelessFloppy` is gone.

## Part 2 — Public interface

```
public protocol FloppyDMA {
    mutating func floppyToMemory(nextByte: () -> UInt8?, ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func floppyFromMemory(accept: (UInt8) -> Bool, ram: [UInt8], interrupts: inout UInt32) throws
    // Up to sixteen bytes at a time; by default through the two above.
    mutating func floppyToMemory(nextBytes: (Int) -> (bytes: SIMD16<UInt8>, count: Int), ram: inout [UInt8], interrupts: inout UInt32) throws
    mutating func floppyFromMemory(acceptBytes: (SIMD16<UInt8>, Int) -> Int, ram: [UInt8], interrupts: inout UInt32) throws
}

public struct Floppy {
    public enum Unsupported: Error, Equatable, CustomStringConvertible { case command(UInt8), busy(UInt8), drive(UInt8), nonDMA }
    public enum ImageError: Error, CustomStringConvertible { case size(Int) }
    public static let interrupt: UInt32       // $80, the board's interrupt bit for the controller
    public static let sizes: [Int]            // 737,280, 1,474,560 and 2,949,120 bytes
    public static let pollDelay: UInt64       // 10,000
    public var hasDrive: Bool { get }
    public var hasMedia: Bool { get }
    public private(set) var deadline: UInt64?
    public init(drive: Bool = true)
    public mutating func insert(_ disk: Media) throws
    public mutating func eject()
    public mutating func reset(interrupts: inout UInt32)
    public mutating func read(_ offset: UInt32, interrupts: inout UInt32) -> UInt8
    public mutating func write(_ value: UInt8, to offset: UInt32, now: UInt64, interrupts: inout UInt32) throws
    public mutating func event<DMA: FloppyDMA>(now: UInt64, dma: inout DMA, ram: inout [UInt8], interrupts: inout UInt32) throws
}
```

`offset` is 0 to 8 within the board's floppy block at $02014100; offsets 3 and 6 are none
of the chip's registers in this register set and read 0 (no guest reads them: MacXTMachine
specification, 6.2). `interrupts` is the board's interrupt status word; the
module sets and clears only its own bit. `now` is device time. The consumer calls `event` when
device time has reached `deadline`.

`floppyToMemory` takes bytes from `nextByte` into main memory while the board's DMA channel
has room; `floppyFromMemory` offers bytes of main memory to `accept` while the channel has
them and `accept` answers true. The two calls for sixteen bytes at once move the same bytes: `nextBytes`
is asked for at most so many and answers with those it has and their count, `acceptBytes` is
offered bytes and their count and answers how many it took [MacXT].

## Part 3 — Behaviour

### 3.1 Disk and drive

A disk is an image of 80 cylinders, 2 sides and 9, 18 or 36 sectors of 512 bytes a track
(`sizes`); `insert` refuses another length (`ImageError.size`). Sector r (1-based) of side h of
cylinder c is at byte ((c × 2 + h) × sectors + r − 1) × 512. `insert` and `eject` do nothing to
the head, which stays on its cylinder. Without a drive `insert` is never called (the machine's
rule).

A disk's tracks are **readable** when the head is on a cylinder below 80 and the data rate is
the disk's: 250 kbit/s (rate 2) for 9 sectors, 500 (rate 0) for 18, 1000 (rate 3) for 36
[manual, Table 2-4 and the drive table of section 9; the capacities are the disks'].

A disk turns once in 200,000 [assumed: 300 turns a minute, the 3.5-inch figure of the data
sheet's drive table]; a sector passes the head in 200,000 ÷ sectors (÷ 9 with no disk).

### 3.2 Registers [manual 2.1, the PS/2 register set]

| Offset | Read | Write |
|---|---|---|
| 0 | status register A: bit 7 the interrupt pin; bit 4 high unless there is a drive with its head on cylinder 0; bit 2 high; bit 1 low when the disk in the drive cannot be written, else high; the rest 0 | — |
| 1 | status register B: $C0, bit 5 = DOR bit 0, bit 1 = DOR bit 5, bit 0 = DOR bit 4 | — |
| 2 | DOR, as written | DOR; bit 2 is the reset (3.3); the other bits are only stored |
| 4 | main status (3.4) | DSR: bits 1–0 the data rate; bit 7 a reset that ends by itself (3.3) |
| 5 | the next result byte; 0 when there is none | a command or parameter byte (3.5); nothing while in reset |
| 7 | input register: $78, bits 2–1 the data rate, bit 0 set for the rates 1 and 2 (300 and 250 kbit/s) | CCR: bits 1–0 the data rate |
| 8 | the board's (3.9) | the board's (3.9) |
| other | 0 | nothing |

In status register A the three drive lines read as the levels on the drive cable, where a line
is low when it is active [manual 2.1.1a]; with no drive nothing pulls a line low. The index
line is never seen low [assumed: its pulse is too short to model]. Bit 6 (a second drive) and
bit 7 of the input register (disk change) read 0 [assumed].

### 3.3 Resets [manual 2.2]

At power-on, and after the board's reset (`reset`), DOR is 0: the chip is held in reset. The
drive keeps its disk and its head position; everything else is as `init` leaves it.

While bit 2 of DOR is 0 the chip is in reset: the main status reads 0 and the FIFO takes
nothing. Entering reset (bit 2 from 1 to 0), or writing DSR with bit 7 set while not in reset,
is a **software reset**: a command being given, executing or waiting to be read is dropped,
any deadline is dropped, the interrupt is released, what SENSE INTERRUPT STATUS had to report
is forgotten, and what CONFIGURE sets is back at its default (no implied seeks, polling on).
What SPECIFY set and the data rate stay [manual: "clears all registers except those programmed
by the SPECIFY command"; "will not affect the data rate"].

Leaving reset (bit 2 from 0 to 1, or at once after the DSR reset): the **polling interrupt** is
due `pollDelay` later [manual 8.4 and 6.2.7: "When enabled, a single interrupt is generated
after a RESET"; the delay is assumed, 4.5]. When it comes the interrupt is raised and four
polling statuses, $C0, $C1, $C2 and $C3, wait for SENSE INTERRUPT STATUS. A CONFIGURE that
turns polling off before then cancels it.

### 3.4 Main status [manual 2.1.5, 5.0]

0 in reset. Otherwise: $D0 while result bytes wait (request, direction out, busy); $10 while a
command executes; else $80, with bit 4 set once a command's first byte has been given and
until its last, and bit 0 set from a SEEK or RECALIBRATE until the SENSE INTERRUPT STATUS
that answers it.

### 3.5 Commands [manual 6.0]

A byte written to the FIFO starts a command or is the next parameter of the one being given.
Ten commands are taken, each named by its whole first byte; the lengths include it:

| Byte | Command | Length |
|---|---|---|
| $03 | SPECIFY | 3 |
| $07 | RECALIBRATE | 2 |
| $08 | SENSE INTERRUPT STATUS | 1 |
| $0F | SEEK | 3 |
| $12 | PERPENDICULAR MODE | 2 |
| $13 | CONFIGURE | 4 |
| $4A | READ ID (MFM) | 2 |
| $45 | WRITE DATA (MFM) | 9 |
| $46 | READ DATA (MFM) | 9 |
| $4D | FORMAT TRACK (MFM) | 6 |

Any other first byte stops the machine: `Unsupported.command`. They are the data sheet's other
commands and the other forms of these (multi-track, skip, FM), which no guest was seen to give
(4.1), and the codes the data sheet calls invalid. A byte written while a command executes,
while a head moves, or while result bytes wait stops the machine: `Unsupported.busy`. A drive
number other than 0 in a command's second byte (bits 1–0) stops it: `Unsupported.drive`.

- **SPECIFY** s, h: the step rate is s >> 4. Bit 0 of h set (transfers without DMA) stops the
  machine: `Unsupported.nonDMA`. Nothing else is kept.
- **PERPENDICULAR MODE**: no effect.
- **CONFIGURE** 0, f, p: implied seeks are on when f has bit 6; polling is off when f has
  bit 4 (and a polling interrupt not yet come is cancelled). The FIFO bits of f and p (the
  write precompensation track) have no effect on an image.
- **SENSE INTERRUPT STATUS**: releases the interrupt. Result: if a SEEK or RECALIBRATE has
  ended, its status and the cylinder, and the drive is no longer busy; else the next polling
  status and the cylinder; else the single byte $80 [manual 6.2.4].
- **SEEK** d, n and **RECALIBRATE** d: the head goes to cylinder n, or 0. The drive is busy.
  After (cylinders moved) × (step time) the status $20 (seek end) is ready and the interrupt
  is raised. With no drive a RECALIBRATE finds no track 0: after 79 steps the status is $70
  (abnormal, seek end, equipment check) [manual 6.2.2]. Step time = (16 − step rate) × 500,000
  ÷ (data rate in kbit/s) [manual Table 6-10]. There is no result phase.
- **READ ID** d: executes. If the track is readable: after one sector time the result
  (3.7) with ST1 = ST2 = 0 and the address cylinder, head, 1, 2 [assumed: which of the
  track's addresses comes first]. If not: after two turns of the disk, ST1 = $01, missing
  address mark [manual 6.2.1]. The head is bit 2 of d.
- **READ DATA**, **WRITE DATA**: 3.6. **FORMAT TRACK**: 3.8.

### 3.6 READ DATA and WRITE DATA [manual 6.1.1, 6.1.4, 5.2.5, 7.2]

Parameters d, C, H, R, N, EOT, gap, length. The head is bit 2 of d. With implied seeks on,
the head first goes to cylinder C, taking (cylinders moved) × (step time), and the result will
show seek end. The command executes; then, the first that applies:

1. WRITE DATA and the disk cannot be written: ends at once, ST1 = $02 (not writable).
2. The track is not readable (3.1; no disk included): ends two turns of the disk after the
   seek, ST1 = $01 (missing address mark).
3. C is not the head's cylinder, or H is not the head, or N is not 2: no sector of the track
   has that address. Ends two turns after the seek, ST1 = $04 (no data), and ST2 = $10 (wrong
   cylinder) if it was C.
4. Otherwise sectors move, the first one sector time after the seek and each next one a
   sector time later, starting at R:
   - a sector number that is not on the track (0, or above the track's sectors): ends,
     ST1 = $04;
   - READ: the sector's 512 bytes go to memory through the DMA channel; WRITE: 512 bytes
     come from memory and are written to the image. If the board's register does not give
     the channel to the floppy (3.9), or the channel does not move all 512: ends,
     ST1 = $10 (overrun). A sector the image cannot give: ST1 = $20, ST2 = $20 (data
     error); one it cannot take: ST1 = $02 [assumed for both];
   - the sector number goes up by one. If the sector moved was EOT: ends, ST1 = $80, end of
     cylinder. The board gives the chip no terminal count, and the data sheet says of this
     bit: "Will be set if TC is not issued after Read or Write Data Command" [manual;
     measured: the guests take $40 $80 for a transfer that went well, 4.2].

### 3.7 Result of a transfer [manual 5.3, 7.0]

Seven bytes: ST0, ST1, ST2, the head's cylinder, the head, the sector number, the size code
(N of the command; 2 for READ ID; for FORMAT TRACK see 3.8). ST0 = $40 if ST1 or ST2 is not 0
(abnormal termination), + $20 if an implied seek was part of the command, + the head × 4. The
interrupt is raised with the result and released when its last byte has been read [assumed;
4.5]. After READ and WRITE that ended at EOT the sector number is EOT + 1.

### 3.8 FORMAT TRACK [manual 6.1.7]

Parameters d, N, SC, gap, D. There is no implied seek. The command executes; then:

1. the disk cannot be written: ends at once, ST1 = $02;
2. no disk: ends after two turns, ST1 = $01 [assumed: with no index pulse the real command
   would not end];
3. SC is 0: ends after one turn, normally;
4. otherwise SC addresses of four bytes (cylinder, head, sector, size) are taken from memory
   through the DMA channel, one a sector time. An address not had in full: ends, ST1 = $10.
   If the track is readable at the data rate selected and the address is one the image has on
   this track (the head's cylinder and head, a sector of the track, size 2), that sector is
   filled with 512 bytes D; any other address, or a data rate that is not the disk's, leaves
   nothing [assumed: an image holds one layout]. A sector the image cannot take: ST1 = $02.
   After the last address the command ends normally (ST0 without $40).

The result's last four bytes are the head's cylinder, the head, the number of addresses
taken and N: the data sheet leaves them undefined.

### 3.9 The board's register (offset 8)

No manual. [measured, 4.3]

- Read: bits 1–0 the media code of the disk in the drive — 0 none, 3 for 9 sectors a track,
  2 for 18, 1 for 36 [NeXT: `FD_MID_NONE`, `FD_MID_1MB`, `FD_MID_2MB`, `FD_MID_4MB`]; bit 2 set
  when the board has no drive; the rest 0.
- Write: bit 6 gives the board's DMA channel to the floppy controller (set) or leaves it to
  the SCSI controller (clear): transfers of 3.6 and 3.8 move nothing without it. A write with
  bit 7 set ejects the disk. Other bits have no effect.

---

## Part 4 — Evidence

Measured on MacXT in December 2026 by logging every access to the nine registers and to the
DMA channel: NeXTSTEP 3.3 and OPENSTEP 4.2 starting on the four boards (ROM Rev 2.5 v66 and
Rev 3.3 v74) with the drive empty, with a 1.44 MB disk, with that disk write-protected;
starting from the floppy disk (the ROM's own reads); `fdform` formatting a blank 720 KB,
1.44 MB and 2.88 MB disk in single-user mode; the `disk` program's `eject`.

### 4.1 What the guests use

- **Registers**: all of 0, 1, 2, 4, 5, 7 and 8, at $02014100 (the non-turbo ROM through the
  device-space mirror); no other address of the block.
- **Commands**: the ten of 3.5 and no other; always drive 0; SPECIFY always with DMA
  ($A4 $1E, $D2 $10, $E1 $08, $A4 $20); CONFIGURE always 0, $58, 0 (implied seeks, polling
  off); PERPENDICULAR MODE 2 or 3.
- **The kernel's probe**: reads registers 0, 1, 2, 4, 5 and 7; writes DOR 4, 5, 6, 7 and
  reads each back; DOR 0, then 4; DSR ← 0 and CCR ← 0; CONFIGURE; DSR ← $1F and CCR ← 3;
  SPECIFY; PERPENDICULAR MODE. Afterwards, once a second, DOR ← $14 and reads of DOR,
  register 0 and register 8; DOR ← $14 again before each command. The reset of DSR (bit 7)
  is never used.
- **A disk found**: RECALIBRATE, SENSE INTERRUPT STATUS, CONFIGURE, the rate, SPECIFY, SEEK to
  cylinder 1, SENSE INTERRUPT STATUS, READ ID, then READ DATA commands whose EOT is the last
  sector wanted, each after the DMA channel is set to exactly that many sectors.
- **Formatting** (`fdform`): per side of a cylinder a SEEK, a FORMAT TRACK with SC = the
  track's sectors (9, 18 or 36), size 2 and fill $5A, then READ DATA commands that read the
  track back.
- **Main status**: read before every byte given or taken. The earlier model answered $00 (the
  probe's one read in reset), $80 and $C0; with this one the guests see $00, $80, $81, $90
  and $D0 and go on the same.

### 4.2 Results the guests accept

Every READ and WRITE that moved all its sectors ends as ST0 with $40, ST1 = $80; the ROM and
both kernels go on as after a success. A read at a data rate that is not the disk's is how the
ROM finds the density of a 1.44 MB disk: four reads at 1 Mbit/s fail (two of them ask for
size 3), it recalibrates, and the reads at 500 kbit/s go well.

### 4.3 The board's register

- Reads gave 0 with the drive empty and 2 with a 1.44 MB disk; `fdform` on 720 KB and 2.88 MB
  disks chose 9 and 36 sectors a track from the codes 3 and 1.
- With bit 2 forced on, both kernels configure the controller once and read the register six
  times in a start; with it off and the drive empty they read it once a second (59 and 70
  times in the same start).
- The guests write the register with bit 6 set before a floppy transfer ($40, $42 with a
  1.44 MB disk) and clear before a SCSI one ($00, $02): the low bits they write are the media
  code they read.
- Eject: SEEK to cylinder 79, then $C0 written; the register reads 0 afterwards.
- With a write-protected disk bit 1 of status register A reads 0 where it otherwise reads 1,
  and the kernel gives no WRITE DATA.

### 4.4 The earlier model and this one

Eleven of these runs were compared between the module as it was and as it is: the guests gave
the same commands with the same parameters in the same order (in two runs the kernel's
DOR ← 4, its motor switched off, comes once or twice more or less), and left the same disk
images: the formatted disk byte for byte, the mounted disk with the same four sectors
written, one byte of a time stamp apart. What differs is what the controller answers, by
design:

| | Earlier | Now | Basis |
|---|---|---|---|
| ST0 after a READ or WRITE with implied seeks that ended at EOT | $40 | $60 | [manual 7.1: seek end for "a READ or WRITE with implied seek"] |
| Wrong data rate, no disk | ST1 $04 after one sector time | ST1 $01 after two turns | [manual 6.2.1] |
| READ ID's sector number | the last sector number used, 0 at first | 1 | 3.5 |
| FORMAT TRACK's time | two turns | one turn | [manual 6.1.7: index pulse to index pulse] |
| Status register A | bits 7 and 1 | and the track 0 and index lines | [manual 2.1.1a] |
| Input register | 0 | $78 and the rate | [manual 2.1.7b] |
| Main status | $80, $C0 | and busy bits | [manual 2.1.5] |
| Polling interrupt | 1 s after a reset | 10 ms | 4.5 |
| Commands in reset, FIFO bytes during a command | taken | ignored / stop | [manual 2.2, 5.1] |
| Other commands, invalid codes, pretrack ≠ 0, drives 1–3, register 8 bit 5 | various | stop the machine / no effect | 4.1 |

The eight starts with an empty drive (four boards, both systems, 600 million instructions) end
with the same registers and picture as before.

### 4.5 Tried both ways

| Rule | Tried | Result |
|---|---|---|
| Interrupt released at the first result byte instead of the last | mount, ROM start, format | the kernel reads status register A after the first byte and takes the other six either way; same commands, same sectors written. Not settled: [assumed] |
| Sector number after EOT: EOT instead of EOT + 1 | the same | same commands. [assumed], read from the data sheet's "tried to access a sector beyond" |
| Polling interrupt 100 µs, 10 ms or 1 s after a reset | the same | same commands. The guests give CONFIGURE 9 to 26 µs after letting the reset go. [assumed] |

---

## Part 5 — Tests

`Tests/Intel82077Tests/FloppyTests.swift`:

| Test | What it fixes |
|---|---|
| `floppyRegistersAtRest` | 3.2 at power-on; DOR, status register B, the data rate. |
| `floppyDriveAndDiskAsTheBoardShowsThem` | 3.9: media codes, no drive, eject; write protect in status register A. |
| `floppyKernelProbe` | 4.1's probe: main status values, polling cancelled, no interrupt. |
| `floppyPollingInterruptAfterAReset` | 3.3: the four statuses, $80 after them, both resets. |
| `floppySeekTakesTheStepRateOfSpecify` | Step times at two rates, busy bit, RECALIBRATE with and without a drive. |
| `floppyReadsAsTheKernelDoes` | READ ID, one sector, a run on another cylinder and head: times, results, memory, the interrupt. |
| `floppyReadsThatFail` | Wrong rate, off the track, wrong head, size and cylinder, overrun, channel not given, no disk. |
| `floppyWritesSectors` | WRITE DATA; overrun; not writable. |
| `floppyFormatsATrack` | `fdform`'s format with interleaved addresses; addresses and rates that leave nothing; overrun. |
| `floppyStopsAtWhatNoGuestGives` | The 246 other command bytes, drives, non-DMA, busy; DOR's reset. |

`FloppyPartsTests.swift`: the place of every sector on the three disks; the result bytes; sectors
through a channel that moves lines, off its lines; a file too short, a data error.

On the board, with the DMA controller: `Tests/MacXTTests/FloppyTests.swift`.

## Part 6 — Not modelled

The data sheet's other commands; drives 1 to 3; transfers without DMA; the FIFO threshold;
terminal count; deleted data, CRC errors and anything else a real disk can do that an image
cannot; a disk change line; the motor (DOR's motor bits are only stored); power-down.
