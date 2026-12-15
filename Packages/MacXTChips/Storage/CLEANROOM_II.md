# SCSITargetKit — Clean Room II specification

| | |
|---|---|
| Module | `SCSITargetKit` (target in `Packages/MacXTChips/Package.swift`, sources in `Storage/Sources/SCSITargetKit/`) |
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

A SCSI target is the device end of the SCSI bus: a disk or CD-ROM drive that receives a
command descriptor block (CDB), possibly exchanges data, and ends with a status byte and a
message. When a command fails the target answers CHECK CONDITION, and the initiator then
issues REQUEST SENSE to learn why (sense key, additional sense code, and for media errors the
failing block address).

This module is the command layer only: one logical unit (LUN 0) holding a block medium. It
does not know about bus phases or timing; the SCSI controller chip model (`NCR53C90SCSI`)
drives the phases and calls `execute` once the CDB has arrived, then moves the reply data or
feeds written blocks back with `write`. Three device kinds exist: a read-only disk or CD
image held in memory, a writable hard disk backed by an image file, and a CD-ROM drive with
removable media. The devices identify as this emulator's own products, not as any marketed
drive.

The medium is an `EmulatorMedia.Media` (from the `MacXTHost` package), a fixed-size block
store with `byteCount`, `isWritable`, `read(range) -> Data?` (nil when the range is outside
the medium) and `write(bytes, at:) -> Bool` (false when not writable or out of range).
`Media(data:)` is never writable.

## 3. Public interface (fixed)

```swift
import EmulatorMedia
import Foundation

public struct SCSITarget {
    public enum Medium { case disk, cdROM }                        // implicitly Equatable/Hashable
    public enum ImageError: Error { case invalidSize, cannotOpen(String) }

    public struct Reply {
        public var status: UInt8
        public let data: Data
        public var dataOut = 0
        public var message: UInt8 { 0 }
    }

    public let medium: Medium
    public let blockSize: Int
    public let isRemovable: Bool
    public var clockTime: Int?
    public var transformRead: ((inout Data) -> Void)?

    public var blockCount: Int { get }
    public var writable: Bool { get }
    public var hasMedia: Bool { get }

    public init(url: URL, medium: Medium) throws
    public init(image: Data, medium: Medium) throws
    public init(writableDisk url: URL, backend: Media.Backend = .standard) throws
    public init(cdROMDrive media: Media?) throws

    public mutating func insert(_ media: Media) throws
    public mutating func eject()
    public mutating func reset()
    public mutating func write(_ block: [UInt8]) -> Bool
    public mutating func execute(_ cdb: [UInt8]) -> Reply
}
```

`Reply` has no public initializer. `message` is always 0 (COMMAND COMPLETE).

## 4. Programming model

### 4.1 Devices and their properties

| | `init(image:medium:)` / `init(url:medium:)` | `init(writableDisk:backend:)` | `init(cdROMDrive:)` |
|---|---|---|---|
| medium | as given | disk | cdROM |
| block size | 512 disk, 2048 cdROM | 512 | 2048 |
| removable | no | no | yes |
| writable | never | yes (if the file opened writable) | never |

- `blockCount` = medium byte count ÷ block size (integer division), 0 without medium.
- `writable` = medium is disk, a medium is present and it is writable.
- `hasMedia` = a medium is present.

**Construction.**
- `init(image:)`: throws `invalidSize` unless the byte count is positive, a whole multiple
  of the block size, and at most 4 294 967 295 blocks. The bytes are copied, so a `Data`
  slice works and every reply's `data` is indexed from 0.
- `init(url:medium:)`: reads the whole file (memory-mapped where safe) and continues as
  `init(image:)`; file errors propagate unchanged.
- `init(writableDisk:backend:)`: opens the file as a writable `Media` with the given backend;
  if that fails or the result is not writable, throws `cannotOpen(url.path)`. Then the same
  size rule as above with 512-byte blocks (`invalidSize`).
- `init(cdROMDrive:)`: an empty drive; if a medium is given it is inserted (may throw).

**Removable media.** On a non-removable target `insert` and `eject` silently do nothing.
- `insert`: throws `invalidSize` if the medium is smaller than one block or has more than
  4 294 967 295 blocks; a ragged tail is allowed (it is simply not addressable). Installs
  the medium and clears pending sense.
- `eject`: removes the medium. Pending sense is kept.

`reset()` clears pending sense. Nothing else (media, write position) changes.

### 4.2 Sense and CHECK CONDITION

The target keeps one pending sense record: key, additional sense code (ASC), and an optional
block address. Initially (and after clearing) key 0, ASC 0, no address.

A failing command stores a new record and returns status 2 with empty `data` and
`dataOut` 0. Successful commands leave the record alone, except REQUEST SENSE, which
reports and then clears it. **[compat]**

| Situation | Key | ASC | Address |
|---|---|---|---|
| malformed CDB or field | 5 | $24 | — |
| unknown opcode | 5 | $20 | — |
| LUN ≠ 0 | 5 | $25 | — |
| block range beyond the medium | 5 | $21 | yes |
| MODE SENSE of saved values | 5 | $39 | — |
| no medium | 2 | $04 | — |
| write or format on a non-writable target | 7 | $27 | — |
| medium read failed | 3 | $11 | the first requested block |
| `write` failed | 3 | $03 | the block being written |

Addresses are stored truncated to 32 bits.

### 4.3 Checks applied to every CDB, first failure wins

1. Empty CDB → $24.
2. The opcode must be one of: six-byte $00, $03, $04, $08, $0A, $12, $1A, $1B; ten-byte $25,
   $28, $2A. Otherwise → $20.
3. The CDB must have exactly that length, and its last (control) byte must be 0 → else $24.
4. LUN = top three bits of byte 1. A non-zero LUN → $25, except for INQUIRY and REQUEST
   SENSE, which accept any LUN.

### 4.4 Commands

**TEST UNIT READY ($00).** Bytes 1–4 must be zero ($24). No medium → not ready. Otherwise
success, no data.

**INQUIRY ($12).** Byte 1 bits 0–4, byte 2 and byte 3 must be zero ($24). The answer is 36
bytes, cut to the allocation length in byte 4 (0 gives nothing):

| Bytes | Value |
|---|---|
| 0 | $7F if LUN ≠ 0; else 5 for a cdROM medium, 0 for disk |
| 1 | $80 for a cdROM medium (even with LUN ≠ 0, and even for a non-removable CD image), else 0 |
| 2, 3, 4 | 1, 1, 31 |
| 5–7 | 0 |
| 8–15 | `MacXT` followed by three spaces |
| 16–31 | removable: `CD-ROM DRIVE` + 4 spaces; else writable: `HARD DISK` + 7 spaces; else `READ ONLY IMAGE` + 1 space |
| 32–35 | `0001` |

**REQUEST SENSE ($03).** Same field rule as INQUIRY (a violation replaces the pending record
with $24). The answer, in fixed sense format, is 18 bytes, zero except: byte 0 = $F0 when the
record has an address, else $70; byte 2 = key; bytes 3–6 = address, big-endian, when present;
byte 7 = 10; byte 12 = ASC. Allocation length 0 gives the first 4 bytes; otherwise the
answer is cut to the allocation length. The record is then cleared.

**READ CAPACITY ($25).** Bytes 1–8 must be zero ($24). No medium → not ready. Answer: 8 bytes,
last block number (`blockCount` − 1) then block size, each as 32-bit big-endian.

**FORMAT UNIT ($04).** Only byte 1 bits 0–4 are checked ($24). Not writable (including no
medium) → $27. Otherwise success; nothing is changed.

**START STOP UNIT ($1B).** Byte 1 bits 1–4, byte 2 and byte 3 must be zero, and byte 4 may
only use bit 0 (start) — plus bit 1 (eject) on a removable target ($24 otherwise). If byte 4
has eject without start (low two bits = binary 10) the medium is ejected. Success, no data.

**MODE SENSE ($1A).** Checks in this order:
1. byte 1 bits 0, 1, 2, 4 and byte 3 must be zero → $24;
2. page control (byte 2 bits 6–7): 1 (changeable) → $24; 3 (saved) → $39; 0 and 2 are
   treated alike;
3. no medium → not ready;
4. page code (byte 2 bits 0–5) must be 0, 1, 3, 4 or $3F → $24.

The answer is a 4-byte header, then an 8-byte block descriptor unless byte 1 bit 3 (disable
block descriptors) is set, then the page(s); `$3F` returns pages 1, 3, 4, 0 in that order.
The result is cut to the allocation length in byte 4 (0 gives nothing). All multi-byte fields
are big-endian.

Header: byte 0 = total length of the uncut answer minus 1; byte 1 = 0; byte 2 = $80 when not
writable, else 0; byte 3 = 8 with a descriptor, 0 without.

Descriptor: byte 0 = 0; bytes 1–3 = `blockCount`, capped at $FFFFFF; byte 4 = 0; bytes
5–7 = block size.

| Page | Length | Contents (others zero) |
|---|---|---|
| 0 | 4 | $00, $02, $80, $00 |
| 1 | 4 | $01, $02, $00, $1B |
| 3 | 24 | byte 0 = $03, byte 1 = $16; bytes 10–11 = 32 (sectors per track); bytes 12–13 = block size; byte 15 = 1; byte 20 = $80 for disk, $A0 for cdROM medium |
| 4 | 20 | byte 0 = $04, byte 1 = $12; bytes 2–4 = cylinders = ⌈`blockCount` ÷ 128⌉; byte 5 = 4 (heads) |

**READ ($08, $28) and WRITE ($0A, $2A).** Checks in this order:
1. no medium → not ready;
2. a write on a non-writable target → $27;
3. ten-byte form only: byte 1 bits 0–4 and byte 6 must be zero → $24.

Block address and count: six-byte form — address is the low 5 bits of byte 1 and bytes 2–3
(21 bits), count is byte 4 with 0 meaning 256. Ten-byte form — address is bytes 2–5,
count bytes 7–8; a count of 0 succeeds at once with no data and no range check.

If address + count exceeds `blockCount` (computed without overflow), the whole command fails
with $21, recording the requested address if it is at or past the end, otherwise
`blockCount`.

A write succeeds with no data and `dataOut` = count × block size, and sets the target's
write position to the address. The controller then hands the blocks over with `write`.

A read fetches the block range from the medium (failure → key 3 / $11 with the address),
passes it through `transformRead` if set, then through the clock adjustment (4.6) if
`clockTime` is set, and returns it with status 0.

### 4.5 `write(block)`

Stores the given bytes at write position × block size. If the target is not writable or the
medium refuses (for example past the end), the pending sense becomes key 3, ASC $03, address
= write position, and the call returns false; the position does not move. On success the
position advances by one block and the call returns true.

### 4.6 Root file system clock adjustment **[compat]**

NeXTSTEP refuses to trust the hardware clock when it is far from the last-write time stored
in the root file system's superblock. So when `clockTime` (host seconds since 1970) is set,
reads that contain the root superblock see a recent time in it. The medium itself is never
changed; every qualifying read is adjusted again.

Finding the superblock (done once and remembered; forgotten on `insert`, `eject`, and a
successful `write` of block 0):
- the medium must be at least 512 bytes; look at its first 1024 bytes (or fewer if smaller);
- bytes 0–3 must be ASCII `NeXT`, `dlV2` or `dlV3` (a NeXT disk label);
- the signed 32-bit big-endian value at 92 (sector size) must be 512, 1024, 2048 or 4096;
- the 16-bit value at 112 is the front porch (in sectors);
- byte 188 names the root partition, `a`…`h` (0–7);
- the partition's base sector is the signed 32-bit value at 190 + 46 × partition; it must lie
  inside the looked-at bytes and be ≥ 0;
- the superblock starts at (front porch + base) × sector size + 8192 bytes and must fit
  1376 bytes inside the medium.

Adjusting a read: only when the read covers the whole 1376-byte superblock. If the 32-bit
value at superblock offset 1372 is $00011954 (UFS magic), take the signed 32-bit time at
offset 32. If it differs from `clockTime` by more than 5 184 000 seconds (60 days), those four
bytes of the returned data become `clockTime` − 60, big-endian, truncated to 32 bits. Exactly
60 days' difference is left alone. The adjustment runs after `transformRead`, so the hook
sees the stored time.

## 5. How MacXT uses it

The session builds the targets: SCSI ID 0 is `init(writableDisk:backend: .standard)` for the
startup disk; the next free ID is `init(cdROMDrive:)` with the disc's `Media` or nil;
the older app path uses `init(url:medium:)`. After building, every target gets
`clockTime` = host time now. With a NeXTdimension board on a non-standard screen, every
target gets a `transformRead` that patches the Window Server driver as it is read.
The targets are handed to the ESP controller (`NCR53C90SCSI`), which owns them by ID, calls
`reset()` on each at a SCSI bus reset, `execute` after a command phase (status, data and
`dataOut` drive the next phase) and `write` for each block of a data-out phase, and can turn
a reply's status to 2 itself when a block write fails. The machine finds the CD drive as the
lowest ID with `isRemovable`, reads `hasMedia` for the UI, and changes discs with `insert` /
`eject` through the board's `scsiTarget` subscript.

## 6. Test vectors

All verified against the checkpoint build. "S" = REQUEST SENSE with allocation 18, shown as
its bytes 0, 2, 3–6, 12 when relevant. Data in hex.

| # | Steps | Expected |
|---|---|---|
| 1 | `init(image:)` with 0, 511, 513 bytes (disk), 512 bytes (cdROM); 2048 bytes cdROM; 512 bytes disk | `invalidSize` ×4; ok, 1 block of 2048, not writable, not removable; ok, 1 block of 512 |
| 2 | 8-block disk image: INQUIRY alloc 255 | 36 bytes `00 00 01 01 1F 00 00 00` + "MacXT   READ ONLY IMAGE 0001" |
| 3 | empty `cdROMDrive(nil)`: INQUIRY alloc 36 bytes 8…; alloc 8; LUN 1 (byte 1 = $20) alloc 4 | "MacXT   CD-ROM DRIVE    0001"; `05 80 01 01 1F 00 00 00`; `7F 80 01 01` |
| 4 | 4096-byte cdROM image: INQUIRY bytes 0–1, product | `05 80`, "READ ONLY IMAGE " |
| 5 | empty drive: TEST UNIT READY; S; S again | status 2; `70 00 02 00 00 00 00 0A 00 00 00 00 04 00…`; all-clear `70 00 00 … 0A …` |
| 6 | opcode $FF; REQUEST SENSE alloc 0; then alloc 2 | `70 00 05 00`; `70 00` (record already cleared) |
| 7 | 8-block disk: READ CAPACITY; empty drive READ CAPACITY | `00 00 00 07 00 00 02 00`; status 2 |
| 8 | 129-block read-only disk: MODE SENSE page $3F alloc 255 | `3F 00 80 08 00 00 00 81 00 00 02 00 01 02 00 1B 03 16 00 00 00 00 00 00 00 00 00 20 02 00 00 01 00 00 00 00 80 00 00 00 04 12 00 00 02 04` + 14×`00` + `00 02 80 00` |
| 9 | same, byte 1 = 8 (no descriptor) | first 4 bytes `37 00 80 00`, then the same pages |
| 10 | drive with 300-block disc: page 4; page 3 without descriptor | `1F 00 80 08 00 00 01 2C 00 00 08 00 04 12 00 00 03 04` + 14×`00`; `1B 00 80 00 03 16 00…00 00 20 08 00 00 01 00 00 00 00 A0 00 00 00` |
| 11 | MODE SENSE byte 2 = $FF / $7F / $02 / byte 1 = $10; byte 2 = $83 | ASC $39 / $24 / $24 / $24; success 36 bytes starting `23 00 80 08` |
| 12 | 8-block disk: READ(10) LBA 7 count 2; LBA 9 count 1; READ(6) all-zero | S `F0 05 00000008 21`; `F0 05 00000009 21`; `F0 05 00000008 21` (count 256) |
| 13 | writable 8-block file: INQUIRY product; FORMAT; MODE SENSE header (DBD, page 0, alloc 4) | "HARD DISK       "; status 0; `07 00 00 00` |
| 14 | same: WRITE(10) LBA 6 count 2; `write` 512×$EE, 512×$DD, 512×$CC; S; READ(10) LBA 5 count 3, first byte of each block | `dataOut` 1024; true, true, false; `F0 03 00000008 03`; `00 EE DD` |
| 15 | `writableDisk` on a missing path; on a 1000-byte file | `cannotOpen(path)`; `invalidSize` |
| 16 | read-only disk: WRITE(6) count 1; `write`; FORMAT; FORMAT with byte 2 = 5 | ASC $27 key 7; false, S `F0 03 00000000 03`; key 7 $27; key 7 $27 |
| 17 | disk: START STOP byte 4 = 2; byte 4 = 1 | $24; success |
| 18 | drive with 4096-byte disc: opcode $FF, START STOP byte 4 = 2, `hasMedia`, S, TEST UNIT READY, S | success; false; ASC $20 (kept across eject); status 2; key 2 ASC $04 |
| 19 | drive: insert 2049-byte medium; insert 2047-byte medium; fail a command then insert | `blockCount` 1; `invalidSize` (old medium stays); sense clear |
| 20 | disk target: insert and eject | ignored: still 8 blocks, has medium |
| 21 | disk: opcode $2F (10 bytes); READ(10) with byte 1 = $20; REQUEST SENSE byte 1 = $20; REQUEST SENSE byte 1 = 1 | $20; $25; succeeds with 18 bytes; status 2 and S shows $24 |
| 22 | disk: READ(10) byte 1 = 1; empty drive READ(10) byte 1 = 1 | $24; key 2 $04 (medium check first) |
| 23 | 64-block disk: label "NeXT", sector size 512 at 92, front porch 2 at 112, `a` at 188, base 0; magic at 9216+1372; time 0; `clockTime` 10 000 000; READ(10) LBA 18 count 3 bytes 32–35 | `00 98 96 44` (9 999 940) |
| 24 | same, LBA 18 count 2 (superblock not wholly inside) | `00 00 00 00` |
| 25 | stored time 4 816 000 (exactly 60 days off); 4 815 999 | unchanged `00 49 7C 80`; `00 98 96 44` |
| 26 | as 23 with a `transformRead` that records bytes 32–35 and sets byte 0 to $77 | hook saw `00 00 00 00`; result byte 0 `77`, time `00 98 96 44` |

## 7. Not modelled

LUNs other than 0, linked commands, vital product data pages, MODE SELECT, defect lists,
READ/WRITE variants beyond the four opcodes, VERIFY, PREVENT/ALLOW MEDIUM REMOVAL, unit
attention after a media change or reset, real formatting, bus phases and timing (see
`NCR53C90SCSI`), audio CD commands.
