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

Notation: multi-byte fields are big-endian. "fail(K, C)" = CHECK CONDITION (3.3).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `SCSITargetKit` and test target `SCSITargetKitTests` of `Packages/MacXTChips/Package.swift` (tools 6.0, macOS 14+). Depends on `EmulatorMedia` (package `MacXTHost`). |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/SCSITargetKit/SCSITarget.swift` | 294 | The `SCSITarget` value type: construction/validation, insert/eject, sense state, CDB execution, mode pages, block writes, NeXT disk-label/superblock clock adjustment, optional read transform. Imports EmulatorMedia and Foundation. |
| `Tests/SCSITargetKitTests/SCSITargetTests.swift` | 148 | Swift Testing; see Part 4. |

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
[2] = 1; [3] = 1; [4] = 31; [5–7] = 0; vendor [8–15] = "MacXT   "; product
[16–31] = "CD-ROM DRIVE    " if removable, else "HARD DISK       " if writable, else
"READ ONLY IMAGE "; revision [32–35] = "0001". **[compat]** the emulator's own identity: no
marketed drive is modelled.
Returned truncated to allocation length byte 4 (0 → empty).

**$03 REQUEST SENSE** (fixed format): same byte-1/2/3 check. 18 bytes: [0] = $F0 if an LBA
is recorded else $70; [2] = key; [3–6] = LBA if recorded; [7] = 10; [12] = code. Then clear
sense (reset). Allocation byte 4: 0 → 4 bytes (SCSI-1); else truncated to it.

**$25 READ CAPACITY(10)**: bytes 1–8 must be 0 else fail(5, $24). No media: fail(2, $04).
Data: blockCount − 1 (4 bytes), blockSize (4 bytes).

**$04 FORMAT UNIT**: byte 1 AND $1F must be 0 else fail(5, $24). Writable: status 0 (nothing
done). Else fail(7, $27).

**$1B START STOP UNIT**: byte 1 AND $1E, byte 2, byte 3 must be 0, and byte 4 AND ($FC if
removable else $FE) must be 0; else fail(5, $24). If byte 4 AND 3 = 2 (LoEj, stop): eject
(removable only). Status 0.

**$1A MODE SENSE(6)**: byte 1 AND $17 and byte 3 must be 0 else fail(5, $24). Page control =
byte 2 >> 6: 1 (changeable) → fail(5, $24); 3 (saved) → fail(5, $39); 0/2 treated alike. No
media: fail(2, $04). descriptor = byte 1 bit 3 (DBD) clear.
- Header: [length, 0, $80 if not writable else 0, 8 if descriptor else 0].
- Block descriptor (if any): 0, min(blockCount, $FFFFFF) as 3 bytes, 0, blockSize as 3 bytes.
- Pages: code = byte 2 AND $3F; $3F → pages 1, 3, 4, 0 in that order; else that page; any
  unknown page → fail(5, $24).
- header[0] := total length − 1. Truncate to allocation byte 4.

Mode pages (geometry 4 heads × 32 sectors; cylinders = blockCount / 128, plus 1 if that is 0
or there is a remainder):
- Page 0: [$00, $02, $80, $00].
- Page 1: [$01, $02, $00, $1B].
- Page 3 (24 bytes): [$03, $16], 8 zero bytes, sectors per track (2 bytes = 32), block size
  (2 bytes), interleave [0, 1], 4 zero bytes, flags ($80 disk / $A0 cdROM), 3 zero bytes.
- Page 4 (20 bytes): [$04, $12], cylinders (3 bytes), heads (4), 14 zero bytes.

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
key 3, code $03, LBA = writeLBA; return false. Otherwise: if writeLBA was 0, forget the
superblock cache (a new label); writeLBA += 1; return true.

### 3.7 Read path, read transform and clock adjustment **[compat]**

1. data := media.read(range) (nil → failure, 3.5 step 7).
2. If `transformRead` is set, apply it to data.
3. If `clockTime` is nil, return data.
4. Locate the root superblock once (cached until insert/eject/write of block 0), from the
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
| `scsiInquiryAndCapacity` | Inquiry bytes/strings for both media, allocation truncation (0, 1, 5, 36, 255), LUN 1 → $7F, READ CAPACITY values, TEST UNIT READY ok. |
| `scsiReadBoundariesAndZeroCounts` | READ(6) count 0 = 256; zero-count READ(10) succeeds even at LBA $FFFFFFFF; reads to the end; out-of-range sense $F0/5/$21 with LBA rules; overflow-safe range check. |
| `scsiCheckConditionAndReset` | Invalid CDB lengths/fields → $24; unknown opcode → $20; zero-allocation sense = 4 bytes; sense cleared by REQUEST SENSE; INQUIRY preserves sense; LUN → $25; write-protect 7/$27; reset clears sense, keeps data. |
| `scsiImageFileIsUnchanged` | URL-backed CD image reads correctly, refuses writes, file unchanged; missing file throws. |
| `scsiSuppliedMediaReadback` | Opt-in (`MACXT_SCSI_MEDIA`): real ISO images read back. |
| `scsiReadBenchmark` | Opt-in (`MACXT_SCSI_BENCHMARK=1`): 20,000 64 KiB READ(10)s from an 8 MiB image with the clock adjustment on; checksum. Reference: 43 ms (memory-copy bound; no change made). |

## Part 5 — Not modelled
LUNs other than 0, linked commands, VPD pages, MODE SELECT, defect lists, READ/WRITE beyond
the four opcodes, unit-attention after media change, bus phases (see NCR53C90SCSI).
