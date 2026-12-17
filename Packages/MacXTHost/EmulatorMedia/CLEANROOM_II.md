# EmulatorMedia and EmulatorMediaHost — Clean Room II specification

| | |
|---|---|
| Module | Two targets in `Packages/MacXTHost/Package.swift` sharing the folder `EmulatorMedia/`: `EmulatorMedia` (sources in `Sources/EmulatorMedia/`) and `EmulatorMediaHost` (sources in `Sources/EmulatorMediaHost/`, depends on `EmulatorMedia`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the platform facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word (including the internal names listed there, which
   tests reach through `@testable import`). How state is stored, what private helpers exist,
   how the files are organised, and what things are called inside the targets are yours to
   choose. Do not try to guess the earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests, the app tests listed
   in section 5 and the headless boots (which read and write disk images through `Media`)
   must all agree.
4. Items marked **[compat]** are emulator policy, not anything POSIX, the NeXT disk format or
   I/O Kit requires. Reproduce them.

## 2. What the component is

**EmulatorMedia** is the storage layer under every emulated drive (SCSI disk, CD-ROM, floppy).
A `Media` is a fixed-length run of bytes that can be read by byte range and, if allowed,
overwritten in place. It never grows or shrinks. It can be backed by:

- bytes in memory (always read-only);
- a regular image file, opened read-only or read-write;
- a host raw device such as `/dev/rdisk5` (always read-only). Devices can only be read in
  whole device blocks, so reads are widened to block boundaries and trimmed. A CD drive that
  reports 2,352-byte blocks delivers raw CD sectors: CD-ROM Mode 1 sectors carry 12 sync
  bytes (`00`, ten `FF`, `00`), a 3-byte address, a mode byte (1), 2,048 user bytes and 288
  bytes of error correction; only the user bytes are presented;
- an image file in "SSD mode": the same file, but with a bounded in-memory read cache and
  write-through, and with the file locked against any other user.

Writable image files are locked with `flock` so that two emulators (or the app's own Disk
First Aid) cannot write the same image at once.

It also has `DiskImageTools`, which creates blank hard-disk images and repairs one specific
CD image — the OPENSTEP 4.2 User CD — so the NeXT ROM can boot it. A NeXT disk label is a
block beginning `dlV3` whose big-endian 16-bit words up to offset $22E are summed (32-bit, with
the carry above bit 15 folded back once) to give the checksum stored at $22E; the on-disk
label number at offset 4 is zero while summing. The CD ships with a primary label the ROM
rejects; its backup label (at byte 8,192) is used to build a corrected primary label that
names the boot file `sdmach`.

**EmulatorMediaHost** finds whole optical discs in the Mac's drives through the I/O Kit
registry, and unmounts and ejects one through Disk Arbitration.

## 3. Public interface (fixed)

### 3.1 EmulatorMedia

```swift
import Foundation

public final class Media: @unchecked Sendable {
    public enum MediaError: Error, CustomStringConvertible {
        case cannotOpen(String, String)          // (path, reason)
        case empty(String)                       // (path)
        public var description: String
    }
    public enum Backend: String, Sendable {
        case standard, solidState
    }
    public let url: URL?
    public let byteCount: Int
    public let isWritable: Bool
    public let backend: Backend
    public init(data: Data)
    public init(url: URL, writable: Bool = false, backend: Backend = .standard) throws
    public func read(_ range: Range<Int>) -> Data?
    public func write(_ bytes: [UInt8], at offset: Int) -> Bool
}

public enum DiskImageTools {
    public enum ImageError: Error, LocalizedError {
        case unsupported, invalidSize
        public var errorDescription: String? { get }
    }
    public static func createBlankHardDisk(at url: URL, mebibytes: Int) throws
    public static func createBootableOpenStepCopy(from source: URL, to destination: URL) throws
    public static func validateOpenStepCD(at url: URL) throws
}

// Internal, used by the package tests through @testable import:
enum Transfer {
    static func complete(_ count: Int, _ step: (_ done: Int) -> Int) -> Bool
}
enum RawSector {
    static let size = 2352
    static let payload = 2048
    static let header = 16
    static let sync: [UInt8]                     // 00 FF FF FF FF FF FF FF FF FF FF 00
    static func userData(in raw: Data, skip: Int, count: Int) -> Data?
}
```

### 3.2 EmulatorMediaHost

```swift
import Foundation

public struct HostDisc: Identifiable, Hashable {
    public let bsdName: String
    public let name: String
    public let byteCount: Int
    public var id: String { get }                // == bsdName
    public var url: URL { get }                  // file URL "/dev/r" + bsdName
    public static func inserted(mediaClasses: [String] = ["IOCDMedia", "IODVDMedia", "IOBDMedia"]) -> [HostDisc]
}

@MainActor
public final class HostDiscEject {
    public init?(url: URL) throws
    public func eject() async throws
}
```

`HostDisc`'s memberwise initialiser is not public; equality and hashing cover all three
stored properties.

## 4. Behaviour

### 4.1 Opening a Media

`init(data:)`: `url` nil, `byteCount` = `data.count`, never writable, backend `standard`. Reads
come from a private copy of the data (a `Data` with a non-zero start index works).

`init(url:writable:backend:)` (P = `url.path`):

1. **Opening.** If `writable` is true, try to open P read-write.
   - If that open succeeds and P is a regular file: take an exclusive, non-blocking `flock`
     on it, then check that P still names the same file (device and inode) that was opened.
     If the lock is refused or the file changed, close it and throw
     `cannotOpen(P, "Disk is in use or changed while opening; try again after first aid finishes")`.
     **[compat]**
   - If it succeeds and P is a device, no lock is taken.
   - If the read-write open fails for any reason (permissions, read-only volume …), fall back
     silently to step 1b — the result is simply not writable. **[compat]**
   1b. Otherwise open P read-only; failure throws `cannotOpen(P, strerror(errno))`, e.g.
   "No such file or directory". A read-only open takes no lock.
2. **Size.** A character or block device is asked for its block size and block count
   (`DKIOCGETBLOCKSIZE` = ioctl $40046418, 32-bit result; `DKIOCGETBLOCKCOUNT` = ioctl
   $40086419, 64-bit result). If either fails the size is 0. Otherwise the size is block
   count × 2,048 when the block size is 2,352, else block count × block size. Anything else
   has the size of its end-of-file offset.
3. A size of 0 closes the descriptor and throws `empty(P)` (so `/dev/null` gives "/dev/null is
   empty", with either backend).
4. **SSD mode** (`backend == .solidState`) additionally requires a regular file and a second
   non-blocking `flock` on the same descriptor — exclusive when the descriptor was opened
   read-write, shared when read-only. Failure closes and throws
   `cannotOpen(P, "SSD mode requires an unlocked regular disk image")`. **[compat]**
   Consequences: several read-only SSD opens may coexist; a read-only SSD open blocks any
   writable open of the same image (and vice versa); a plain read-only `standard` open is
   never blocked and never blocks.
5. `url` = the given URL, `byteCount` = the size, `backend` as given, `isWritable` = opened
   read-write and not a device.

The descriptor (and with it every lock) is released when the `Media` is deallocated.

### 4.2 Reading

`read(range)` returns nil if `range.lowerBound` < 0 or `range.upperBound` > `byteCount`.
Otherwise it returns exactly `range.count` bytes as a fresh `Data` whose indices start at 0;
later writes never change a `Data` already returned. An empty range inside the bounds returns
empty `Data` without touching the file. A short or failed host read gives nil (never partial
data).

- Memory: the bytes at those offsets.
- Regular file, `standard`: a positioned read of exactly the range.
- Device with 2,352-byte blocks: user-data offset u lives in raw sector ⌊u / 2048⌋. Read the
  raw sectors from ⌊lower / 2048⌋ to ⌈upper / 2048⌉ (exclusive) in one positioned read and
  extract with `RawSector.userData(in:skip:count:)` (skip = lower − first sector × 2048); a
  sector that is not valid Mode 1 makes the whole read nil.
- Other device: read from lower rounded down to a block boundary to upper rounded up, and
  return the requested part.
- `solidState`: see 4.4.

`Media` with the `standard` backend does no locking of its own; the caller serialises.
`solidState` is safe to use from several threads.

### 4.3 Writing

`write(bytes, at: offset)` returns false, writing nothing, unless the media is writable,
`offset` ≥ 0, `offset` ≤ `byteCount` and `bytes.count` ≤ `byteCount` − `offset` (overflow-safe;
`Int.max` and negative offsets are simply refused). An empty write at any offset up to and
including `byteCount` succeeds. Otherwise the bytes are written in place with a positioned
write carried through to the last byte (4.5); true only if all were written. There is no
buffering and no `fsync`. In-memory media always refuse.

### 4.4 SSD mode cache **[compat]**

The file is seen in pages of 65,536 bytes (the last page may be short). Up to 64 pages are
kept in memory.

- A read is assembled from pages. A page not in memory is read from the file (its full
  length, or up to the end of the image) and kept; when 64 pages are already kept, the page
  that was *loaded* longest ago is dropped first. Using a kept page does not make it newer
  (first-in, first-out, not least-recently-used). If any page read fails, the whole read
  returns nil (pages loaded earlier in the same read stay kept).
- A write goes to the file at once. On success every kept page it touches is updated in
  memory to match; pages not kept are not loaded; the loading order is unchanged. On failure
  (for example, a file-size limit after part of the bytes reached the disk) every page the
  write touched is dropped from memory so the next read sees what the file now holds, and
  false is returned.
- Changes made to the file by anyone else are not noticed while a page stays kept (vector 9).

### 4.5 Positioned transfers (`Transfer.complete`)

`complete(count, step)` moves `count` bytes by calling `step(done)` with the number of bytes
already moved (starting at 0); `step` returns what the system call returned.

- `count` 0: returns true without calling `step`.
- A negative result with `errno == EINTR`: call again with the same `done`.
- A negative result with any other `errno`, or 0: stop, false.
- A positive result r: `done` += r; finished (true) once `done` ≥ `count`.

### 4.6 Raw sector extraction (`RawSector.userData`)

`raw` is a whole number of 2,352-byte sectors (any start index). The result is a buffer of
`count` bytes, initially all zero, representing user-data bytes `skip` … `skip + count − 1`
where raw sector k carries user bytes 2048·k … 2048·k + 2047 at raw offsets 16 … 2063.
Every sector in `raw` is checked — bytes 0–11 must be the sync pattern and byte 15 must be 1
— even if it does not overlap the request; any failure gives nil. Bytes 12–14 and 2064–2351
are ignored. Requested bytes not covered by any sector in `raw` stay zero.

### 4.7 Blank hard disks

`createBlankHardDisk(at:mebibytes:)`: `mebibytes` outside 16…2048 throws
`ImageError.invalidSize` and creates nothing. Otherwise *create exclusively* (4.9) a file whose
length is set to `mebibytes` × 1,048,576 (sparse; reads as zeros).

### 4.8 The OPENSTEP 4.2 User CD **[compat]**

Checking (`validateOpenStepCD`, and the first half of `createBootableOpenStepCopy`). Opening
the source is done with `FileHandle`; failure to open throws whatever Foundation throws.
Then, every failure below throws `ImageError.unsupported`:

1. The file is exactly 512,180,224 bytes long.
2. 7,680 bytes can be read at offset 8,192 (the backup label, L).
3. In L: bytes 0–3 are `dlV3`; bytes 4–7 are the big-endian value 4; bytes 12–35 are
   `OPENSTEP_4.2` followed by twelve zero bytes; bytes $5C–$5F are 2,048; bytes $7C–$7F are
   $10; bytes $80–$83 are $30; bytes $84–$93 are `mach_kernel` followed by five zero bytes.
4. With bytes 4–7 of L zeroed, the folded checksum of the 279 words at 0, 2, …, $22C equals
   the 16-bit value at $22E.
5. The 28 bytes at file offset $18000 are
   `FE ED FA CE 00 00 00 06 00 00 00 01 00 00 00 05 00 00 00 04 00 00 02 78 00 00 00 01`.

Repair (L with bytes 4–7 still zero): bytes $7C–$83 become `00 00 00 30 FF FF FF FF`; bytes
$84–$93 become `sdmach` followed by ten zero bytes; the checksum is recomputed and stored at
$22E–$22F (high byte first).

`createBootableOpenStepCopy(from:to:)`: check and repair as above (nothing is created when it
fails), then *create exclusively* the destination, copy the entire source into it, and
overwrite its first 7,680 bytes (offset 0, the primary label position) with the repaired L.
The rest of the copy, including the backup label at 8,192, equals the source. The source is
never written.

### 4.9 Exclusive creation

Used by both creators: the path is created with create + exclusive + write-only and mode 0600.
If anything already exists there — a file, or a symbolic link even if dangling — creation
fails with an `NSError` in `NSPOSIXErrorDomain` carrying the errno (EEXIST, code 17), and the
existing item is untouched. After the contents are written the file is synchronised to disk
and closed; if writing or synchronising throws, the new file is closed and deleted and the
error rethrown.

### 4.10 Error texts

| Value | Text |
|---|---|
| `MediaError.cannotOpen(p, r).description` | `Could not open p: r` |
| `MediaError.empty(p).description` | `p is empty` |
| `ImageError.invalidSize.errorDescription` | `Choose a hard disk size from 16 through 2048 MiB.` |
| `ImageError.unsupported.errorDescription` | `Unsupported CD image. This tool requires the verified OPENSTEP 4.2 User CD layout, its backup disk label, and its m68k boot loader. No repair was made.` |

### 4.11 EmulatorMediaHost: finding discs

`HostDisc.inserted(mediaClasses:)` looks, for each class name in order, at every I/O Kit
service matching that class (a failed lookup is skipped). A service counts if its property
`Whole` is boolean true and it has a string `BSD Name` not already collected. Its `byteCount`
is the `Size` property as an integer (0 if missing). Its `name` comes from the nearest ancestor
in the service plane (searching parents recursively) that has a `Device Characteristics`
dictionary: its `Vendor Name` and `Product Name` strings, each trimmed of spaces, empty ones
dropped, joined by one space; `name` is that text followed by ` (` BSD name `)`, or the BSD
name alone if the text is empty. The result is sorted by BSD name with Finder-style
numeric-aware comparison (`disk2` before `disk10`). An empty class list gives an empty array.

### 4.12 EmulatorMediaHost: ejecting

`HostDiscEject(url:)`:
- returns nil, without throwing, when `url.path` does not start with `/dev/` (image files are
  never ejected);
- otherwise finds the currently inserted disc (default classes) whose `url` equals it, makes a
  Disk Arbitration session and a disk object from its BSD name; if any of that fails it throws
  `NSError(domain: "EmulatorMediaHost.CDEject", code: 1)` with localized description
  `The selected optical disc is no longer available.`

`eject()` schedules the session on the main run loop (common modes), asks Disk Arbitration to
unmount the whole disk with default (non-forcing) options and, if that succeeds, to eject it
with default options. It returns when the last step is done. A refusal at either step throws
`NSError(domain: "EmulatorMediaHost.CDEject", code: <dissenter status>)` whose description is
the dissenter's status string, or `The drive refused to eject (it may be in use).` when it has
none. Either way the session is unscheduled first, and the object stays alive until the answer
arrives even if the caller drops it.

## 5. How MacXT uses it

- `SCSITargetKit.SCSITarget` (MacXTChips) wraps fixed images in `Media(data:)`, opens writable
  disks with `Media(url:writable: true, backend:)` and refuses them unless `isWritable`; it
  reads blocks with `read(_:)` and writes with `write(_:at:)`. `Intel82077.Floppy` reads and
  writes floppy images the same way. `NeXTBus`, `NeXTMachine`, `BoardRegisters`, `Emulator`
  and `Windowless` pass `Media` values through.
- `SessionDiskActions` opens inserted discs/floppies with `Media(url:writable:)`, creates blank
  disks with `DiskImageTools.createBlankHardDisk`, and runs `validateOpenStepCD` then
  `createBootableOpenStepCopy`, showing `ImageError` texts in dialogs.
- `EmulatorSession` publishes `HostDisc.inserted()` for the CD menu (refreshed while running)
  and builds its hard disk with `SCSITarget(writableDisk:backend: .standard)`. At the
  checkpoint no app code calls `HostDiscEject` or selects `.solidState`; both are exercised
  only by tests (`SolidStateDiskTests` uses `.solidState`), but they are part of the public
  interface and must be kept.
- App tests depending on the details: `CDROMDriveTests` (`url`, `byteCount`, `isWritable`,
  `MediaError` on missing and empty files, raw-device and raw-CD reads when enabled by
  environment, `HostDisc.inserted(mediaClasses: ["IOMedia"])` finding `disk0` at
  `/dev/rdisk0` with no partitions, and an empty class list), `DiskFirstAidTests` (a writable
  `Media` and Disk First Aid exclude one another; an existing `flock` refuses a writable open),
  `SolidStateDiskTests` (both backends), `FloppyDriveTests`, `FloppyRewriteTests`,
  `EmulatorTests`, and the SCSI/floppy package tests in MacXTChips.

## 6. Test vectors

All verified against the checkpoint build. Bytes in hex. P is the path of the file used.

| # | Steps | Expected |
|---|---|---|
| 1 | `Media(data: [01 02 03 04])`: `byteCount`, `read(1..<3)`, `read(0..<5)`, `read(4..<4)`, `write([09], at: 0)`, `url`, `isWritable`, `backend` | 4, `02 03`, nil, empty, false, nil, false, `.standard` |
| 2 | file `00 00 00 00`, writable: `write([A5 5A], at: 1)`, `read(0..<4)`, `write([01 02], at: 3)`, `write([], at: 4)`, `write([01], at: -1)`, `isWritable` | true, `00 A5 5A 00`, false, true, false, true |
| 3 | while 2 is open: second writable open of P; read-only open of P | throws `Could not open P: Disk is in use or changed while opening; try again after first aid finishes`; succeeds, not writable, reads `00 A5 5A 00` |
| 4 | file with mode 0444 opened `writable: true` | succeeds; `isWritable` false; `write` false |
| 5 | empty file; missing file; `/dev/null` (standard); `/dev/null` (solidState) | `P is empty`; `Could not open P: No such file or directory`; `/dev/null is empty`; `/dev/null is empty` |
| 6 | writable standard open held; then solidState read-only open of P | throws `Could not open P: SSD mode requires an unlocked regular disk image` |
| 7 | solidState read-only open held: `isWritable`, `backend`; writable open; plain read-only open; second solidState read-only open | false, `.solidState`; throws "Disk is in use …"; succeeds; succeeds |
| 8 | `RawSector.userData` with two Mode 1 sectors whose user byte i is (i + 7·sector) mod 256: skip 2046 count 4; only sector 0, skip 2046 count 4; sector 1 with mode byte 2, skip 0 count 1; empty raw, skip 0, count 3 | `FE FF 07 08`; `FE FF 00 00`; nil; `00 00 00` |
| 9 | 70-page zero image, solidState read-only: read byte 0; another process writes `77` at 0; read byte 0; read one byte from each of pages 1–63; read byte 0 again; read byte 0; read one byte of page 64; read byte 0; standard open reads byte 0 | `00`, `00`, then `00` (still kept), then `77` after page 64 pushed page 0 out; standard: `77` |
| 10 | `Transfer.complete` with scripted results: count 10, [4, EINTR, 6]; count 10, [4, 0]; count 0, []; | true, calls at done = 0, 4, 4; false, calls at 0, 4; true, no calls |
| 11 | `createBlankHardDisk(mebibytes: 15)`; then 16; then 16 again at the same path | throws `invalidSize`, no file; file of 16,777,216 bytes, mode 600; throws `NSError` POSIX code 17 |
| 12 | error texts of `cannotOpen("/x", "y")`, `empty("/z")`, `invalidSize`, `unsupported` | as table 4.10: `Could not open /x: y`, `/z is empty`, … |
| 13 | fixture CD (512,180,224 bytes; L at 8,192 as checked in 4.8, label number 4, checksum `ED 96`; loader header at $18000; first bytes `80 00 00 00`): validate; copy | both succeed |
| 14 | the copy of 13: bytes 0–7; $7C–$93; $22E–$22F; bytes 7680–7683; bytes 8192–8199 and 8192+$22E | `64 6C 56 33 00 00 00 00`; `00 00 00 30 FF FF FF FF 73 64 6D 61 63 68` + ten `00`; `C1 A7`; `00 00 00 00`; `64 6C 56 33 00 00 00 04` and `ED 96` (backup label untouched) |
| 15 | validate a 4-byte file; validate a missing file; fixture with L's label number set to 9; fixture with one byte of L changed (checksum wrong) | `unsupported`; Foundation file-not-found error (not `ImageError`); `unsupported`; `unsupported` |
| 16 | `HostDisc.inserted(mediaClasses: ["IOMedia"])` on the build Mac; `inserted(mediaClasses: [])` | contains `disk0` with `url.path` `/dev/rdisk0`, `id` `disk0`, `byteCount` > 0, `name` "<vendor product> (disk0)"; empty |
| 17 | `HostDiscEject(url:)` with a file URL outside `/dev/` | nil, nothing thrown |

## 7. Not modelled

Writing to host devices, growing or shrinking images, raw CD modes other than Mode 1, CD
audio, compressed or sparse image formats beyond what the file system provides, general NeXT
disk-label editing, repair of any CD other than the one described, and noticing external
changes to an image while the SSD cache holds a page.
