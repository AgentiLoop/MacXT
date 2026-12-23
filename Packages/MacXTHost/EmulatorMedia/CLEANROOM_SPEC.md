# EmulatorMedia — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTHost/EmulatorMedia/`, with two library products:
`EmulatorMedia` (the `Media` block store used by every drive model, and `DiskImageTools` for
creating images) and `EmulatorMediaHost` (finding and ejecting discs in the host Mac's optical
drives).
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading every source and test file of the package (MacXT HEAD
e5b2fc3). The OPENSTEP 4.2 label checks are what was verified against one CD image with the
NeXT ROM, not a general NeXT disk-label validator. Policy choices are marked **[compat]**.

Notation: multi-byte fields are big-endian. Offsets in hex are byte offsets within the stated
block.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: targets and library products `EmulatorMedia`, `EmulatorMediaHost` and test target `EmulatorMediaTests` of `Packages/MacXTHost/Package.swift` (tools 6.0, macOS 14+). Depends on `EmulatorMedia`. |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/EmulatorMedia/Media.swift` | 95 | `Media`: range checks, the activity count, in-memory media; the `MediaStore` protocol its bytes come from. |
| `Sources/EmulatorMedia/FileStore.swift` | 140 | Opening and locking (`OpenedFile`), whole transfers, `FileStore`: a file, read around. |
| `Sources/EmulatorMedia/DeviceStore.swift` | 117 | `DeviceStore`: a raw device, read by windows that are kept; `RawSector`: Mode 1 extraction. |
| `Sources/EmulatorMedia/LaidOutStore.swift` | 66 | `LaidOutStore`: a medium made of pieces of another. |
| `Sources/EmulatorMedia/AppleCDLayout.swift` | 65 | A CD's Apple partition map in blocks instead of sectors. |
| `Sources/EmulatorMedia/DiskImageTools.swift` | 126 | `DiskImageTools`: blank hard disks; validation and bootable copy of the OPENSTEP 4.2 User CD; exclusive creation. |
| `Sources/EmulatorMediaHost/HostDisc.swift` | 43 | `HostDisc`: enumerates whole optical media in the host's drives through the I/O Kit registry. |
| `Sources/EmulatorMediaHost/HostDiscEject.swift` | 63 | `HostDiscEject`: unmount-then-eject of one host disc through Disk Arbitration, as async/await. |
| `Tests/EmulatorMediaTests/MediaTests.swift` | 77 | Swift Testing; see Part 4. |
| `Tests/EmulatorMediaTests/StoreTests.swift` | 98 | Windows of a device, bad blocks, raw CDs, files that change, laid out media. |
| `Tests/EmulatorMediaTests/DiskImageToolsTests.swift` | 151 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

### 2.1 `public final class Media: @unchecked Sendable`

| Member | Behaviour |
|---|---|
| `enum MediaError: Error, CustomStringConvertible` | `cannotOpen(String, String)` → "Could not open PATH: REASON"; `empty(String)` → "PATH is empty". |
| `let url: URL?` | nil for in-memory media. |
| `let byteCount: Int` | |
| `let isWritable: Bool` | |
| `init(data: Data)` | In-memory, read-only (3.1). |
| `init(url: URL, writable: Bool = false) throws` | File or device (3.1). |
| `func read(_ range: Range<Int>) -> Data?` | 3.2. |
| `func write(_ bytes: [UInt8], at offset: Int) -> Bool` | 3.3. |

The descriptor is closed when the object is deallocated. Not thread-safe; callers serialise.

### 2.2 `public enum DiskImageTools`

| Member | Behaviour |
|---|---|
| `enum ImageError: Error, LocalizedError { case unsupported, invalidSize }` | `errorDescription`: unsupported → "Unsupported CD image. This tool requires the verified OPENSTEP 4.2 User CD layout, its backup disk label, and its m68k boot loader. No repair was made."; invalidSize → "Choose a hard disk size from 16 through 2048 MiB." |
| `static func createBlankHardDisk(at url: URL, mebibytes: Int) throws` | 3.4. |
| `static func createBootableOpenStepCopy(from source: URL, to destination: URL) throws` | 3.6. |
| `static func validateOpenStepCD(at url: URL) throws` | Runs the label check of 3.5 on the file; throws on any failure; writes nothing. |

### 2.3 `public struct HostDisc: Identifiable, Hashable` (EmulatorMediaHost)

| Member | Behaviour |
|---|---|
| `let bsdName: String` | e.g. "disk7". |
| `let name: String` | Display name (3.7). |
| `let byteCount: Int` | |
| `var id: String` | = bsdName. |
| `var url: URL` | file URL "/dev/r" + bsdName (raw device). |
| `static func inserted(mediaClasses: [String] = ["IOCDMedia", "IODVDMedia", "IOBDMedia"]) -> [HostDisc]` | 3.7. |

The memberwise initialiser is internal.

### 2.4 `@MainActor public final class HostDiscEject` (EmulatorMediaHost)

| Member | Behaviour |
|---|---|
| `init?(url: URL) throws` | 3.8. |
| `func eject() async throws` | 3.8. |

---

## Part 3 — Detailed behaviour

### 3.1 Media construction (Media.swift)

- `init(data:)`: url nil, byteCount = data.count, not writable; reads are served from the
  data.
- `init(url:writable:)`:
  1. If writable requested: open read-write; success marks "opened for writing".
  2. If not open yet: open read-only. Failure → `cannotOpen(path, system error string for
     errno)`.
  3. If the path is a character or block device: query the device block size
     (DKIOCGETBLOCKSIZE, ioctl $40046418, 32-bit) and block count (DKIOCGETBLOCKCOUNT, ioctl
     $40086419, 64-bit). If both succeed: device block := block size; byteCount := count ×
     (2048 if the block size is 2352, else the block size). If either fails, byteCount stays
     0. A device is never writable, even if opened read-write. **[compat]**
  4. Otherwise (regular file): byteCount := file length (seek to end); device block := 1.
  5. byteCount ≤ 0 → close the descriptor and throw `empty(path)`.
  6. isWritable := opened for writing (step 1) and not a device.

### 3.2 read(range)

1. Range must lie within [0, byteCount] (lower ≥ 0, upper ≤ byteCount); else nil.
2. In-memory: return a copy of those bytes (indices from 0).
3. Empty range: empty Data.
4. Raw CD device (device block 2352): first = lower / 2048; last = ceil(upper / 2048). Read
   (last − first) × 2352 bytes at first × 2352 by positioned read (3.2.1); failure → nil. For
   each 2352-byte raw sector: require byte 0 = $00, bytes 1–10 = $FF, byte 11 = $00 (sync
   pattern) and byte 15 = $01 (Mode 1); otherwise nil. Take bytes 16…2063 (2048 bytes of user
   data). Return the requested slice of the concatenated user data.
5. Otherwise: round the range down/up to the device block (1 for files) — start = floor(lower
   / block) × block, end = ceil(upper / block) × block — read end − start bytes at start
   (3.2.1); failure → nil; return the requested slice (or the whole buffer when no rounding
   was needed).

#### 3.2.1 Positioned transfers

A positioned read or write is repeated until every byte is done: a call the system
interrupted (EINTR) is made again, and a call that moved fewer bytes than asked is continued
at the byte where it stopped. Any other error, or a call that moves no bytes, fails the
transfer.

### 3.3 write(bytes, offset)

Return false unless writable, offset ≥ 0 and offset + count ≤ byteCount (images never grow).
Otherwise a positioned write (3.2.1); true iff every byte was written. No buffering, no sync.

### 3.4 createBlankHardDisk(url, mebibytes)

mebibytes outside 16…2048 → throw `invalidSize` (nothing created). Otherwise exclusive-create
(3.9) and set the file length to mebibytes × 1,048,576 (sparse, reads as zeros).

### 3.5 OPENSTEP 4.2 User CD label check and repair

Input checks (any failure → `unsupported`):
1. File length is exactly 512,180,224 bytes.
2. Read 7,680 bytes at offset 8,192 (the backup disk label); must get all 7,680.
3. Label checks: bytes 0–3 = "dlV3"; long at 4 = 4 (the label's own block number); bytes
   12–35 = "OPENSTEP_4.2" followed by 12 zero bytes; long at $5C = 2048 (sector size); long at
   $7C = $10; long at $80 = $30; bytes $84–$93 = "mach_kernel" followed by 5 zero bytes.
4. Set bytes 4–7 to zero (NeXT checksums omit the on-disk block number).
5. Checksum: sum the 279 big-endian 16-bit words at offsets 0, 2, …, $22C into a 32-bit
   accumulator; result = low 16 bits of (sum + (sum >> 16)). It must equal the 16-bit value
   stored at $22E.
6. The 28 bytes at file offset $18000 must be FE ED FA CE 00 00 00 06 00 00 00 01 00 00 00 05
   00 00 00 04 00 00 02 78 00 00 00 01 (an m68k Mach-O boot loader header).

Repair of the in-memory label:
7. Bytes $7C–$83 := 00 00 00 30 FF FF FF FF.
8. Bytes $84–$93 := "sdmach" followed by 10 zero bytes (boot file name).
9. Recompute the checksum (step 5 method, bytes 4–7 still zero) and store it at $22E–$22F.

The resulting 7,680-byte label is the repaired primary label. **[compat]**

### 3.6 createBootableOpenStepCopy(source, destination)

1. Open the source for reading; run 3.5 (throws before anything is created).
2. Exclusive-create the destination (3.9); copy the whole source (`CLEANROOM_II.md` 4.9); then
   overwrite the first 7,680 bytes of the destination with the repaired label.
The source is never modified. Everything past byte 7,680 is identical to the source.

### 3.7 HostDisc.inserted(mediaClasses)

For each media class name in order: find all matching I/O Kit services (skip the class if the
lookup fails). For each service:
- Require property "Whole" = true and a string "BSD Name"; skip a BSD name already collected.
- Search the service's parents (recursively, service plane) for the property "Device
  Characteristics" (a dictionary); take its "Vendor Name" and "Product Name", trim spaces,
  drop empty ones, join with one space.
- name := that drive string followed by " (" + bsdName + ")", or just bsdName if the string is
  empty. byteCount := property "Size" as an integer, 0 if absent.
Return all discs sorted by BSD name using localized standard (numeric-aware) comparison, so
"disk2" precedes "disk10".

### 3.8 HostDiscEject

- init?(url): if the path does not start with "/dev/" → return nil (image files are never
  ejected). Otherwise find a currently inserted HostDisc whose `url` equals url, create a
  Disk Arbitration session and a disk object from its BSD name; if any step fails, throw an
  NSError with domain "EmulatorMediaHost.CDEject", code 1 and description "The selected optical
  disc is no longer available."
- eject(): suspend until done. Schedule the session on the main run loop (common modes).
  Unmount the whole disk with default (non-forced) options — a volume in use by another
  application is not forced off. If unmount is refused → finish with that dissenter. Otherwise
  request an eject; finish with its dissenter (or none).
- finish: unschedule the session; with a dissenter, throw NSError(domain
  "EmulatorMediaHost.CDEject", code = dissenter status, description = dissenter status string
  or "The drive refused to eject (it may be in use)."); without, return normally. The object
  keeps itself alive until finish runs.

### 3.9 Exclusive create (both creators)

Open the path with create + exclusive (+ write-only), permissions 0600. Fails if anything
exists at the path — including a symbolic link, even one to an existing image — and the
existing file is untouched (error = the POSIX errno). Run the writer, then flush to disk and
close. If the writer or flush throws: close, delete the new file, rethrow.

---

## Part 4 — Test files

| Test | Behaviour pinned |
|---|---|
| `memoryIsReadOnlyAndRangeChecked` | In-memory: byteCount, slice read, out-of-range read nil, write refused. |
| `fileRoundTrip` | Writable file: 2-byte write at offset 1 reads back in place. |
| `transfersContinueAfterShortAndInterruptedCalls` | 3.2.1 with a scripted call: whole, short then continued at the right offset, interrupted then repeated, zero bytes needs no call. |
| `transfersFailOnErrorsAndOnNoProgress` | 3.2.1: a call that moves nothing, or fails with another error, ends the transfer as failed. |
| `fileTransfersLargerThanOneCallArriveWhole` | A 3 MiB file: write then read of all but the first and last byte round-trips; ranges past the end are refused. |
| `blankSizeZerosAndNoOverwrite` | 1024 MiB image has exact length and zero blocks at start, middle, end; creating over an existing file or a symlink to it throws and leaves it alone; sizes −1, 0, 15, 2049, Int.max throw `ImageError` and create nothing. |
| `repairChangesOnlyPrimaryLabelAndPreservesSource` | A synthetic fixture validates; the copy's first 8 bytes are "dlV3" + zeros, $7C–$83 and $84–$93 as in 3.5, checksum valid, rest identical to the source, length unchanged; source unmodified; copying onto the source or an existing copy throws. |
| `rejectsUnsupportedOrCorruptImagesBeforeCreatingOutput` | Corrupting the magic, identity, sector size, checksum or loader header throws `ImageError` and creates no output; a 4 KiB file fails validation. |
| `localVerifiedCDMatchesEarlierBootedCopy` | Opt-in (`MACXT_OPENSTEP_SOURCE`, `MACXT_OPENSTEP_REFERENCE`): repairing the real CD gives a byte-identical copy of a known-good image. |

EmulatorMediaHost has no tests (it needs host hardware).

## Part 5 — Not modelled
Writing to devices, growing images, raw CD modes other than Mode 1, CD audio, sparse or
compressed image formats, general NeXT disk-label editing, label repair of any other CD.
