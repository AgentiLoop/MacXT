# SCSITargetKit — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTChips/SCSITargetKit/` (library product `SCSITargetKit`), a
single-LUN SCSI-2 target command layer backed by a disk/CD image: read-only image, writable
hard disk, or removable CD-ROM drive.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading `Sources/SCSITargetKit/SCSITarget.swift` (MacXT HEAD
dfa9050) and the package's test file. CDB layouts, status and sense codes are SCSI-2's (ANSI
X3.131-1994); which commands are answered is what NeXTSTEP's driver accepts. Policy choices
are marked **[compat]**. This is a command layer only; bus phases and DMA belong to the
NCR53C90SCSI package.

MODE SENSE, and the version INQUIRY states, were re-derived in December 2026 from the SCSI-2
standard (clauses 8.2.5, 8.2.10, 8.3.3, 9.3.3 and 14.3.3, in the text kept at Johannes
Gutenberg University Mainz), from NeXT's own programs and headers, and from what the guests
were measured to ask. Those two paragraphs of 3.5 say for each rule what it rests on:
**[SCSI-2]** with the clause, **[measured]** with the section of Part 6, which has the
evidence, or **[assumed]**.

Notation: multi-byte fields are big-endian. "fail(K, C)" = CHECK CONDITION (3.3).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `SCSITargetKit` and test target `SCSITargetKitTests` of `Packages/MacXTChips/Package.swift` (tools 6.0, macOS 14+). Depends on `EmulatorMedia` (package `MacXTHost`). |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; where the source comes from (not clean-room); hashes. |
| `Sources/SCSITargetKit/SCSITarget.swift` | 230 | The `SCSITarget` value type: the medium, the commands, what is kept between them. |
| `Sources/SCSITargetKit/CommandBlock.swift` | 60 | `CommandBlock`: a command's operation, unit, reserved bits and extent. |
| `Sources/SCSITargetKit/Sense.swift` | 40 | `Sense`: why a command failed, thrown where it is found, and REQUEST SENSE's answer. |
| `Sources/SCSITargetKit/ModeParameters.swift` | 70 | `ModeParameters`: MODE SENSE's answer. |
| `Sources/SCSITargetKit/RootClock.swift` | 60 | `RootClock`: the root superblock and its time. |
| `Tests/SCSITargetKitTests/SCSITargetTests.swift` | 149 | Swift Testing; see Part 4. |
| `Tests/SCSITargetKitTests/ModeSenseTests.swift` | 119 | Swift Testing; MODE SENSE; see Part 4. |

Dependency used from EmulatorMedia (see that package's spec): class/struct `Media` with
`init(data:)`, `init(url:writable:) throws`, `byteCount`, `isWritable`, `read(_ range) ->
Data?` and `write(_ bytes, at offset) -> Bool`.

---

## Part 2 — Public interface (must match exactly)

| Member | Behaviour |
|---|---|
| `public struct SCSITarget` | One target (LUN 0). |
| `enum Medium { case disk, cdROM }` | Block size 512 / 2048. |
| `enum ImageError: Error { case invalidSize, cannotOpen(String) }` | |
| `struct Reply` | `var status: UInt8`, `let data: Data`, `var dataOut: Int = 0` (bytes expected in DATA OUT), computed `message: UInt8` always 0 (COMMAND COMPLETE). |
| `let medium: Medium`, `let blockSize: Int`, `let isRemovable: Bool` | |
| `var blockCount: Int` | media byte count / blockSize (0 without media). |
| `var writable: Bool` | medium is disk AND media present AND media.isWritable. |
| `var hasMedia: Bool` | media present. |
| `init(url: URL, medium: Medium) throws` | Reads the file (memory-mapped if safe) and calls `init(image:medium:)`. Never writable. |
| `init(image: Data, medium: Medium) throws` | 3.1. |
| `init(writableDisk url: URL) throws` | 3.1. |
| `init(cdROMDrive media: Media?) throws` | 3.1. |
| `mutating func insert(_ media: Media) throws` | 3.2. |
| `mutating func eject()` | 3.2. |
| `var clockTime: Int?` | Host time for the superblock adjustment (3.7). nil = off (default). |
| `var transformRead: ((inout Data) -> Void)?` | Consumer hook applied to every READ's data (3.7). |
| `mutating func write(_ block: [UInt8]) -> Bool` | 3.6. |
| `mutating func reset()` | Clears sense (key 0, code 0, no LBA). Never changes media. |
| `mutating func execute(_ cdb: [UInt8]) -> Reply` | 3.4–3.5. |

---

## Part 3 — Detailed behaviour (SCSITarget.swift)

### 3.1 Construction

- `init(image:medium:)`: size = 2048 for cdROM, 512 for disk. Throw `invalidSize` if the image
  is empty, not a multiple of size, or has more than 2^32 − 1 blocks. Copies the bytes into a
  fresh `Media(data:)` (indices normalised to start at 0 even for a slice). isRemovable false.
- `init(writableDisk:)`: open `Media(url:, writable: true)`; if that fails or the media is not
  writable throw `cannotOpen(url.path)`; then size checks as above with 512 (`invalidSize`).
  Medium disk, not removable. Guest writes go straight to the file.
- `init(cdROMDrive:)`: medium cdROM, 2048, removable; if media given, `insert` it (may throw).

Initial sense: key 0, code 0, no LBA. Write LBA 0. Superblock cache: not looked up.

### 3.2 insert / eject (removable drives only; otherwise no-ops)

- insert: throw `invalidSize` if media.byteCount < blockSize or blocks > 2^32 − 1 (a partial
  final block is allowed). Install the media, forget the superblock cache, clear sense.
- eject: remove the media, forget the superblock cache.

### 3.3 Check condition

fail(key = 5, code, lba = none): store sense key, additional sense code and LBA; return
Reply(status 2, empty data, dataOut 0).

### 3.4 execute — validation, in order

1. Empty CDB: fail(5, $24).
2. Length by opcode: 6 bytes for $00, $03, $04, $08, $0A, $12, $1A, $1B; 10 bytes for $25,
   $28, $2A; any other opcode: fail(5, $20) (invalid command).
3. CDB length must equal that exactly and the last (control) byte must be 0; else
   fail(5, $24).
4. LUN = byte 1 >> 5. If LUN ≠ 0 and opcode is not INQUIRY ($12) or REQUEST SENSE ($03):
   fail(5, $25).

Commands other than REQUEST SENSE do not clear pending sense on success. **[compat]**

### 3.5 execute — commands

**$00 TEST UNIT READY**: bytes 1–4 must be 0 else fail(5, $24). Media present: status 0,
no data. Else fail(2, $04).

**$12 INQUIRY**: byte 1 AND $1F, byte 2 and byte 3 must be 0 else fail(5, $24). 36 bytes:
[0] = $7F if LUN ≠ 0, else 5 (cdROM) or 0 (disk); [1] = $80 for cdROM (RMB) else 0;
[2] = 2 (ANSI version: SCSI-2); [3] = 2 (response data format: SCSI-2) **[SCSI-2 8.2.5]**,
as the mode pages are SCSI-2's; with 1 and 1 there the guests give the same commands and
show the same pictures **[measured 6.5]**; [4] = 31; [5–7] = 0; vendor [8–15] = "MacXT   "; product
[16–31] = "CD-ROM DRIVE    " if removable, else "HARD DISK       " if writable, else
"READ ONLY IMAGE "; revision [32–35] = "0001". **[compat]** the emulator's own identity: no
marketed drive is modelled.
Returned truncated to allocation length byte 4 (0 → empty).

**$03 REQUEST SENSE** (fixed format): same byte-1/2/3 check. 18 bytes: [0] = $F0 if an LBA
is recorded else $70; [2] = key; [3–6] = LBA if recorded; [7] = 10; [12] = code. Then clear
sense (reset). Truncated to allocation byte 4; 0 → nothing **[SCSI-2 7.2.6]** (four bytes are asked only of a
target changed back to SCSI-1, 8.2.1).

**$25 READ CAPACITY(10)**: bytes 1–8 must be 0 else fail(5, $24). No media: fail(2, $04).
Data: blockCount − 1 (4 bytes), blockSize (4 bytes).

**$04 FORMAT UNIT**: byte 1 AND $1F must be 0 else fail(5, $24). Writable: status 0 (nothing
done). Else fail(7, $27).

**$1B START STOP UNIT**: byte 1 AND $1E, byte 2, byte 3 must be 0, and byte 4 AND ($FC if
removable else $FE) must be 0; else fail(5, $24). If byte 4 AND 3 = 2 (LoEj, stop): eject
(removable only). Status 0.

**$1A MODE SENSE(6)** **[SCSI-2 8.2.10, 8.3.3]**: byte 1 AND $17 and byte 3 (reserved)
must be 0 else fail(5, $24). Page control = byte 2 >> 6; page code = byte 2 AND $3F. In
this order:
1. Page control 3 (saved values): fail(5, $39), saving parameters not supported
   **[SCSI-2 8.2.10.4]**.
2. The pages asked for: code 0 → none, the header and block descriptor alone
   **[SCSI-2 8.2.10, note 77]**; $3F → every page the medium has, in ascending order; a page
   the medium has → that page; any other code → fail(5, $24).
3. The answer, cut to the allocation length in byte 4 (0 → empty):
   - Header: [mode data length = the whole answer's length − 1, medium type 0, device-specific
     parameter, block descriptor length]. Device-specific parameter: $80 (WP) for a disk that
     is not writable, else 0 **[SCSI-2 table 154]**; always 0 for a CD-ROM, whose byte has no
     such bit **[SCSI-2 table 265]**. The kernels read the bit: a root disk that sets it stops
     them **[measured 6.2]**.
   - Block descriptor, 8 bytes, unless byte 1 bit 3 (DBD) is set: density 0, number of blocks
     (3 bytes), 0, block length (3 bytes). The number is blockCount when it is below 2^24,
     else 0, which means all the unit's blocks **[SCSI-2 8.3.3]**. Without a medium it is 0
     too: the command needs no medium **[assumed; no guest asks a drive, 6.1]**.
   - The pages. Page control 0 (current) and 2 (default) give the values below; 1
     (changeable) gives each page's code and length followed by zeros: nothing can be changed
     **[SCSI-2 8.2.10.2]**.

A disk medium has two pages; a CD-ROM medium has none, clause 14 reserving these two codes
**[SCSI-2 table 267]**. The read-write error recovery page and a vendor page 0, which the
earlier code had, are gone: no guest asks for them **[measured 6.1]**.

- Page 3, format device **[SCSI-2 9.3.3.3]**, 24 bytes: [$03, $16]; tracks per zone 0 (one
  zone); alternate sectors and tracks 0; sectors per track (bytes 10–11) = 32768 / blockSize,
  64 for a disk; data bytes per physical sector (12–13) = blockSize; interleave (14–15) = 1,
  consecutive blocks one after the other; skews 0; byte 20 = $80 (SSEC: soft sectors; the
  standard's table 164 does not allow neither; not removable; cylinder by cylinder); 3 zero
  bytes.
- Page 4, rigid disk drive geometry **[SCSI-2 9.3.3.7]**, 24 bytes: [$04, $16]; number of
  cylinders (bytes 2–4) = blockCount / 256 rounded up, at most $FFFFFF: every block lies on a
  cylinder; heads (5) = 4; starting cylinder of write precompensation (6–8) and of reduced
  write current (9–11) = the number of cylinders, which the standard gives as "disabled"; step
  rate, landing zone, RPL and rotational offset 0; medium rotation rate (20–21) = 3600; 2
  zero bytes.

The geometry is not the image's, which has none. It is what NeXT's disk driver assumes for a
disk that does not answer these pages: tracks of 32 sectors of 1024 bytes, 4 tracks to a
cylinder, 3600 turns a minute **[measured 6.3]**. With it a disk is initialised the same way
whether the pages are asked or not **[measured 6.4]**.

**$08/$28 READ, $0A/$2A WRITE** (write = opcode low nibble $A):
1. No media: fail(2, $04).
2. Write and not writable: fail(7, $27).
3. 6-byte: LBA = (byte1 AND $1F) << 16 | byte2 << 8 | byte3; count = byte 4, 0 → 256.
   10-byte: byte 1 AND $1F and byte 6 must be 0 else fail(5, $24); LBA = bytes 2–5;
   count = bytes 7–8 (0 means 0).
4. count = 0: status 0, no data (no range check).
5. LBA + count > blockCount (computed without overflow): fail(5, $21) with LBA = the
   requested LBA if it is ≥ blockCount, else blockCount. The whole request is rejected.
6. Write: write LBA := LBA; reply status 0, no data, dataOut = count × blockSize.
7. Read: read bytes [LBA × blockSize, +count × blockSize) through 3.7; if the media read
   fails: fail(3, $11) with LBA; else status 0 with the data.

### 3.6 write(block) — one block of a WRITE in progress

If not writable, or no media, or media.write(block at writeLBA × blockSize) fails: sense
key 3, code $03, LBA = writeLBA; return false. Otherwise: if the write began in the first 1024 bytes, forget the superblock cache (a new label); writeLBA += 1; return true.

### 3.7 Read path, read transform and clock adjustment **[compat]**

1. data := media.read(range) (nil → failure, 3.5 step 7).
2. If `transformRead` is set, apply it to data.
3. If `clockTime` is nil, return data.
4. Locate the root superblock once (cached until insert/eject/a write in the label, 3.6), from the
   untransformed block 0 (NeXT disk label):
   - bytes 0–3 must be "NeXT", "dlV2" or "dlV3"; image ≥ 512 bytes;
   - sector size = signed 32-bit at 92, must be 512, 1024, 2048 or 4096;
   - front porch = 16-bit at 112; root partition = byte 188 − 'a', must be 0–7;
   - base = signed 32-bit at 190 + partition × 46, must be ≥ 0;
   - start = (front + base) × sector size + 8192; valid only if start + 1376 ≤ image size.
5. If the superblock lies wholly in this read (range start ≤ start and start + 1376 ≤ range
   end) and the 32-bit value at start + 1372 is $00011954 (UFS magic): let t = signed 32-bit
   at start + 32 (fs_time). If |t − clockTime| > 60 × 86400, replace those 4 bytes in the
   returned data with (clockTime − 60) truncated to 32 bits. The image is never changed.

Rationale (from source): NeXTSTEP 3.3 distrusts the RTC when it is more than 90 days from
the root file system's last write time.

---

## Part 4 — Test file (surveyed by name/comment)

| Test | Behaviour pinned |
|---|---|
| `scsiImageValidationAndSlices` | Sizes 0, 1, 511, 513 rejected for disk; 512 rejected for cdROM; a Data slice reads back with indices from 0. |
| `scsiInquiryAndCapacity` | Inquiry bytes/strings for both media, the SCSI-2 version bytes, allocation truncation (0, 1, 5, 36, 255), LUN 1 → $7F, READ CAPACITY values, TEST UNIT READY ok. |
| `scsiReadBoundariesAndZeroCounts` | READ(6) count 0 = 256; zero-count READ(10) succeeds even at LBA $FFFFFFFF; reads to the end; out-of-range sense $F0/5/$21 with LBA rules; overflow-safe range check. |
| `scsiCheckConditionAndReset` | Invalid CDB lengths/fields → $24; unknown opcode → $20; zero-allocation sense = nothing; sense cleared by REQUEST SENSE; INQUIRY preserves sense; LUN → $25; write-protect 7/$27; reset clears sense, keeps data. |
| `scsiImageFileIsUnchanged` | URL-backed CD image reads correctly, refuses writes, file unchanged; missing file throws. |
| `scsiSuppliedMediaReadback` | Opt-in (`MACXT_SCSI_MEDIA`): real ISO images read back. |
| `scsiReadBenchmark` | Opt-in (`MACXT_SCSI_BENCHMARK=1`): 20,000 64 KiB READ(10)s from an 8 MiB image with the clock adjustment on; checksum. Reference: 43 ms (memory-copy bound; no change made). |

`ModeSenseTests.swift`:

| Test | Behaviour pinned |
|---|---|
| `modeSenseAsTheGuestsAskIt` | The three requests of 6.1 on a 1 GiB disk, byte for byte. |
| `modeSenseGeometryIsWhatNeXTsDriverAssumes` | 64 blocks a track, 4 heads, cylinders rounded up, for six sizes; precompensation off; 3600. |
| `modeSenseHeaderAndBlockDescriptor` | DBD; the length byte; all pages in order at every allocation length; WP on a read-only disk, not on a CD-ROM; a CD-ROM's lack of pages; a drive with no disc. |
| `modeSensePageControlAndRefusals` | Default = current; changeable = zeros; saved → $39; every page a disk lacks and the reserved bits → $24; a copy does not disturb the original. |
| `modeSenseBlockCountThatDoesNotFitIsAllBlocks` | 2^24 blocks: descriptor count 0, 65536 cylinders. |

## Part 5 — Not modelled
LUNs other than 0, linked commands, VPD pages, MODE SELECT, MODE SENSE(10), mode pages
other than a disk's 3 and 4, defect lists, READ/WRITE beyond
the four opcodes, unit-attention after media change, bus phases (see NCR53C90SCSI).

---

## Part 6 — MODE SENSE: evidence

Measured on MacXT in December 2026 by logging every command a target was given, READ and
WRITE apart, with its reply, and by running the guests against replies changed for the run.
ROM Rev 2.5 v66 and Rev 3.3 v74, NeXTSTEP 3.3 and OPENSTEP 4.2.

NeXT's own material used: the `scsimodes(8)` and `disk(8)` manual pages and `/etc/disktab` on
the NeXTSTEP 3.3 disk; `scsi_commands.h` (1991, the mode sense structures `scsimodes` prints
by name) and `bsd/dev/disk_label.h` on the NeXTSTEP 3.3 Developer disc.

### 6.1 What the guests ask

Runs: both systems from the hard disk on the four boards, the CD-ROM drive empty and with a
disc in it; a start from the OPENSTEP 4.2 CD-ROM and its installer onto a blank 1 GiB disk;
NeXTSTEP single-user running `scsimodes`; `disk -i` on a blank second disk under both systems.

- Commands seen, READ and WRITE apart: TEST UNIT READY, REQUEST SENSE, INQUIRY, MODE SENSE(6),
  START STOP UNIT, READ CAPACITY. No MODE SELECT, no MODE SENSE(10).
- MODE SENSE is given only to hard disks, never to the CD-ROM drive, in three forms, all for
  current values with the block descriptor allowed:

| Command | Who, when |
|---|---|
| `1A 00 00 00 3C 00` (no page, room for 60 bytes) | each kernel, once for each hard disk it finds |
| `1A 00 03 00 24 00`, then `1A 00 04 00 24 00` (room for 36) | when `disk -i` or the installer makes a label for a disk that has none (`disk(8)`: "the default disk type information returned by the device driver") |
| `1A 00 03 00 FF 00`, then `1A 00 04 00 FF 00`, with READ CAPACITY | `scsimodes`, as its manual page says: "one for page 3 (format device page), and one for page 4 (rigid disk geometry page)" |

NeXT's `/etc/disktab` says of these: "The Builddisk application and /usr/etc/disk now are able
to automatically determine SCSI disk geometry and capacity for SCSI disks that support the
MODE SENSE command -- no disktab entry is required."

### 6.2 What the kernels take from the first form

Tried on NeXTSTEP 3.3 (NeXTcube) and OPENSTEP 4.2 (NeXTstation Turbo Color), 900 million
instructions, pictures compared:

| Reply changed | Result |
|---|---|
| the command refused | same picture |
| no block descriptor; its count 0; its block length 1024 | same picture |
| the four bytes of a vendor page 0 after the descriptor, as the earlier code sent, or none | same picture |
| WP set on the writable root disk | both kernels stop: "panic: Root device is physically write protected. It must be writeable." |

### 6.3 What NeXT's driver assumes when a disk does not say

With pages 3 and 4 refused, the kernel logs the failed command and `disk -i` goes on with the
driver's own values. The label it writes (`disk_label.h`: `dl_secsize`, `dl_ntrack`,
`dl_nsect`, `dl_ncyl`, `dl_rpm`), read back from the image:

| Disk, 512-byte blocks | System | Sector size | Tracks | Sectors | Cylinders | rpm |
|---|---|---|---|---|---|---|
| 40,960 | NeXTSTEP 3.3 | 1024 | 4 | 32 | 160 | 3600 |
| 409,600 | NeXTSTEP 3.3 | 1024 | 4 | 32 | 1600 | 3600 |
| 409,677 | NeXTSTEP 3.3 | 1024 | 4 | 32 | 1600 | 3600 |
| 409,677 | OPENSTEP 4.2 | 1024 | 4 | 32 | 1600 | 3600 |
| 2,097,152 | NeXTSTEP 3.3 | 1024 | 4 | 32 | 8192 | 3600 |
| 4,194,304 | NeXTSTEP 3.3 | 1024 | 4 | 32 | 16384 | 3600 |

So: 32 sectors of 1024 bytes a track, 4 tracks a cylinder, whole cylinders only, 3600 rpm. The
partition's size comes from READ CAPACITY in every case, not from the cylinders. (An 8,388,608
block disk, 4 GiB, got a label with 0 cylinders and no partition this way: a limit of the
guest's.)

### 6.4 What the driver takes from the pages

With the pages answered, the label follows them: sectors per track × bytes per sector ÷ 1024
gives `dl_nsect`, heads `dl_ntrack`, cylinders `dl_ncyl`. `dl_rpm` is 3600 with the earlier
code's page 4, which had no rotation rate, as with this one; NeXT's structure for the page
ends before that field. `mkfs` is then run with the sectors and the tracks. Tried with `disk -i` on a 409,600 or 409,677 block disk:

| Pages say | Label (sectors, tracks, cylinders) | File system |
|---|---|---|
| 32 sectors, 4 heads, cylinders rounded up (the earlier code) | 16, 4, 3200 or 3201 | made; `fsck` clean |
| 63 sectors, 16 heads | 32, 16, 407 (31.5 is not a sector count) | made; `fsck` clean |
| 1 sector, 1 head | 1, 1, 409600 | `newfs` fails |
| 64 sectors, 4 heads, cylinders rounded up (now) | 32, 4, 1600 or 1601 | made; `fsck` clean; on both systems and on a 20 MiB and a 2 GiB disk too |

With the values of now the label is the one of 6.3, but for the cylinder count of a disk that
is not a whole number of cylinders (1601 for 1600: the standard's "physical cylinders used for
data storage" includes the last, partly used one). Page 4 at its SCSI-2 length of 24 bytes is
read by the driver in its room for 36.

`scsimodes` on the 1 GiB disk now prints: 512 bytes per sector, 64 sectors per track, 4 tracks
per cylinder, 8192 cylinder per volume, 2097151 usable sectors on volume.

### 6.5 The earlier code and this one

| | Earlier | Now | Basis |
|---|---|---|---|
| Sectors per track, cylinders | 32; blocks / 128 rounded up | 64; blocks / 256 rounded up | 6.3 |
| Page 4 | 20 bytes, zeros after the heads | 24 bytes; precompensation and reduced current off; 3600 rpm | [SCSI-2 9.3.3.7] |
| Page 1 (retry count 27), vendor page 0 (`00 02 80 00`) | answered | not there | 6.1, 6.2 |
| Page code 0 | header, descriptor, the vendor page | header and descriptor | [SCSI-2 8.2.10 note 77] |
| All pages ($3F) | 1, 3, 4, 0 | 3, 4 (disk); none (CD-ROM) | [SCSI-2 8.2.10] |
| Changeable values | refused ($24) | each page as zeros | [SCSI-2 8.2.10.2] |
| CD-ROM medium | WP bit set; pages 3 and 4 with RMB | no WP bit; no pages | [SCSI-2 14.3.3] |
| Block count of 2^24 or more | $FFFFFF | 0 | [SCSI-2 8.3.3] |
| Drive with no disc | not ready | answered | assumed |
| INQUIRY version and response format | 1, 1 | 2, 2 | [SCSI-2 8.2.5] |

The same runs with the earlier code and with this one, 900 million instructions: both systems
from the hard disk on the four boards give the same commands in the same order and the same
pictures, pixel for pixel; so does the start from the OPENSTEP 4.2 CD-ROM. NeXTSTEP on the
NeXTcube with a disc in the drive differs in 15 pixels in one spot. The OPENSTEP 4.2 installer
initialises a blank 1 GiB disk and ends at "The hard disk is ready to use as the startup
disk" with both; the disk's label says 16 sectors and 16384 cylinders with the earlier code,
32 and 8192 with this one. A disk that has its label keeps it: the pages are only asked when a
label is made.
