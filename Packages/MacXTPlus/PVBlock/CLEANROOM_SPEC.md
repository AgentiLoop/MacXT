# PVBlock — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTPlus/PVBlock/` (library product `PVBlock`): MacXT's
paravirtual disk, `PVBlockDevice`. A disk image is read and written by the guest through a
block of 32-bit registers and a doorbell, with no SCSI controller, target or DMA channel in
between. This document is also the definition of the register interface, "MacXT PV block
ABI 1", that the guest drivers in `Guest/PVBlock/` are written against.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

The internals were written again in December 2026 by an author who had read them; old and new did
the same over 54,000 random register writes, 6,666 of them transfers.

Scope of evidence: `PVBlockDevice.swift` as it stood in MacXTCore (MacXT HEAD 3f04bd6), its
tests, the bus code that decoded its registers (`NeXTBus.swift`, same commit), and the two
guest drivers `Guest/PVBlock/pvblock.c` and `Guest/PVBlock/root.c`.
Manual: none. No NeXT machine had this device and nothing here comes from NeXT, Motorola or
any other manufacturer's documentation: every register, command and code below is MacXT's
own choice. Choices that a replacement must reproduce because the guest drivers or saved
images rely on them are marked **[compat]**.

Notation: `$` = hexadecimal. Registers are 32 bits wide and big-endian in the guest's address
space. A sector is 512 bytes. "RAM" is the machine's main memory, handed to the device as a
byte array together with the guest physical address of its first byte (`ramBase`).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `PVBlock` and test target `PVBlockTests` of `Packages/MacXTPlus/Package.swift` (tools 6.0, macOS 14+). No dependencies but Foundation and Darwin. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Where the code came from. |
| `PROVENANCE.json` | 12 | The files it was taken from and their SHA-256. |
| `Sources/PVBlock/PVBlockDevice.swift` | 163 | The `PVBlockDevice` class: registers, commands, counters, read transform. |
| `Sources/PVBlock/ImageFile.swift` | 50 | `ImageFile`: opening, lock, flush, bytes at a place in the image. |
| `Tests/PVBlockTests/PVTransferTests.swift` | 123 | Swift Testing; see Part 4. |
| `Tests/PVBlockTests/PVBlockDeviceTests.swift` | 116 | Swift Testing; see Part 4. |

Architecture note: the device is passive and synchronous. It holds an open file descriptor
and a few integers; a command runs to completion inside the register write that rings the
doorbell, and there is no interrupt. It does not know where its registers sit in the guest's
address space beyond the two constants in Part 2; the machine decodes the addresses (3.8).

---

## Part 2 — Public interface (must match exactly)

`public final class PVBlockDevice`

| Member | Behaviour |
|---|---|
| `public static var base: UInt32` | $40000000: the guest physical address of register 0. **[compat]** (both guest drivers map this address). Usable from inlined code in other modules. |
| `public static var registerBytes: UInt32` | 64: the size of the register block. |
| `public static let magic: UInt32` | $4D584244 ("MXBD"). |
| `public static let maximumTransfer: UInt32` | 65536 bytes. |
| `public enum Failure: Error` | `invalidImage`, `inUse`, `system(Int32)` (an errno); thrown by `init` (3.1). |
| `public enum Status: UInt32` | `ok` 0, `invalidCommand` 1, `invalidRange` 2, `ioError` 3, `readOnly` 4. **[compat]** (the drivers treat any non-zero status as failure). |
| `public let sectors: UInt32` | Image size in sectors. |
| `public let writable: Bool` | As given to `init`. |
| `public private(set) var status: Status` | Result of the last command; `ok` initially. |
| `public private(set) var completed: UInt32` | Bytes moved by the last command; 0 initially. |
| `public private(set) var readBytes: UInt64`, `writeBytes: UInt64`, `flushes: UInt64` | Totals since the device was made; never reset. |
| `public var transformRead: ((UnsafeMutableRawBufferPointer) -> Void)?` | 3.7. nil initially. |
| `public init(url: URL, writable: Bool = true, locking: Bool = true) throws` | 3.1. |
| `public func readRegister(_ offset: UInt32) -> UInt32` | 3.2. |
| `public typealias Map = (_ address: UInt32, _ count: Int) -> [Range<Int>]?` | Where a stretch of guest addresses lies in RAM: its pieces in order, nil if any of it is not there. |
| `public func writeRegister(_ value: UInt32, at offset: UInt32, ram: inout [UInt8], ramBase: UInt32, map: Map? = nil) -> [Range<Int>]` | 3.3. Answers the pieces of RAM that a read filled, else none. |
| `public func reset()` | 3.6. |

---

## Part 3 — Detailed behaviour

### 3.1 The image
`init` opens the file at `url` for reading and writing, or for reading only when `writable`
is false, and refuses to follow a symbolic link in the last path component. The open
uses `O_NONBLOCK`, as pre2's `SCSITarget.swift:84` does, so a FIFO cannot wait for a
writer before the regular-file check. A file that cannot
be opened throws `system(errno)`. The file must be a regular file, not empty, a whole number of
sectors long, and at most 2^31 − 1 sectors; otherwise `invalidImage`. (A device node such as
`/dev/null` is not a regular file.)

With `locking` true the device then takes an advisory lock on the file without waiting:
exclusive when writable, shared when read-only. If the lock is held by someone else: `inUse`.
So a second writable device on the same image fails, a writable one fails while a read-only
one is open, and two read-only ones can share. `locking: false` takes no lock; it is for one
image shared with a SCSI target that already holds the lock: the disk the guest starts from (3.10).

`sectors` := file size / 512, fixed at `init`. The file is closed, and its lock released,
when the device is deallocated. The file is never resized.

### 3.2 Registers, as read
`readRegister(offset)`:

| Offset | Name | Value |
|---|---|---|
| 0 | magic | $4D584244 |
| 4 | ABI version | 1 |
| 8 | sectors | `sectors` |
| 12 | sector size | 512 |
| 16 | maximum transfer | 65536 |
| 20 | writable | 1 or 0 |
| 24 | LBA | as last written (3.3) |
| 28 | address | as last written |
| 32 | length | as last written |
| 36 | command | 0 (write-only) |
| 40 | status | raw value of `status` |
| 44 | completed | `completed` |
| 48 | sectors read | `readBytes` / 512, low 32 bits |
| 52 | sectors written | `writeBytes` / 512, low 32 bits |
| 56 | flushes | `flushes`, low 32 bits |

Every other offset, including 60 and any offset that is not a multiple of 4, reads 0.
Reading changes nothing.

### 3.3 Registers, as written
`writeRegister(value, offset, ram, ramBase)`: offset 24 stores LBA, 28 stores address, 32
stores length, each whole and unchecked. Offset 36 is the doorbell: it runs the command
`value` (3.4) before returning. Writes to every other offset are ignored.

### 3.4 Commands
At every doorbell write, first status := ok and completed := 0. Then, by command value:

- **3, flush.** On a read-only device: nothing more (status stays ok, `flushes` unchanged).
  Otherwise the image is synchronised to storage (retried if interrupted); success adds 1 to
  `flushes`, failure sets status `ioError`. LBA, address and length are not looked at.
- **1, read** (image to RAM) and **2, write** (RAM to image), checked in this order:
  1. Command 2 on a read-only device: status `readOnly`.
  2. Status `invalidRange` unless all of: length > 0; length ≤ 65536; length a multiple of
     512; LBA < sectors; length / 512 ≤ sectors − LBA; address ≥ `ramBase`; address −
     `ramBase` ≤ RAM size; length ≤ RAM size − (address − `ramBase`).
  3. The transfer (3.5).
- **Any other value:** status `invalidCommand`.

A refused command moves nothing, changes neither RAM nor the image, and leaves the counters
as they were.

### 3.5 The transfer
`length` bytes move between the image at byte offset LBA × 512 and RAM at address −
`ramBase`, by positioned reads or writes that do not disturb any file position. If the host
moves fewer bytes than asked, the transfer goes on from where it stopped; an interrupted call
is retried. A call that fails, or that moves nothing (the end of a file that has become
shorter), ends the transfer with status `ioError`. In every case completed := the bytes moved
so far, and that count is added to `readBytes` (command 1) or `writeBytes` (command 2). So a
read cut short reports `ioError` together with the partial count, and the bytes that did
arrive are in RAM.

With a `map` (a machine with small or missing memory banks) the bytes go to and from the pieces it
names, through a buffer if there is more than one, so that 3.7 sees them in one. If it answers nil,
or a piece lies outside RAM: `invalidRange`, and nothing moves.

A write only reads RAM: RAM is not copied or changed by it, even when the caller holds
another reference to the same array. Writes are not synchronised to storage one by one;
only the flush command does that. **[compat]** (`root.c` flushes after every synchronous
write of the kernel's).

RAM outside the bytes of a completed read is never touched.

### 3.6 reset()
LBA, address and length := 0; status := ok; completed := 0. The image, its lock, `sectors`,
`writable`, the three counters and `transformRead` stay.

### 3.7 The read transform
When command 1 has moved at least one byte, and `transformRead` is not nil, it is called
once, after the bytes are in RAM and before the register write returns, with exactly the
`completed` bytes where they lie in RAM. It may change them in place. This also happens for
a read that ended in `ioError` with a partial count. It is not called for writes, flushes or
refused commands. What it changes is seen by the guest only: the image is not written.

This is where the machine applies its guest patches for code coming off a disk, as
`SCSITarget.transformRead` is for SCSI reads. MacXT's machine (`NeXTBus`) installs one
function on every PV disk it is given: GuestPatches' `StringTableFix`, then, on a machine
with a NeXTdimension board set to a screen other than 1120 × 832,
`DimensionBoard.describingScreen` (NeXTdimension `CLEANROOM_SPEC.md` 3.11).

### 3.8 How the machine presents the registers (MacXT `NeXTBus`)
Not part of this module, recorded here because it is part of the ABI the guest sees:

- With a PV disk attached, guest physical addresses $40000000–$4000003F are the register
  block. Without one, those addresses are decoded as on a machine without the device.
- A long read at a multiple of 4 returns the register; a byte read its addressed byte, most
  significant first; word reads are made of byte reads.
- Only a long write at an offset that is a multiple of 4 reaches `writeRegister`, with
  the machine's main memory and its base address ($04000000). Byte and word writes are
  decoded as if the device were not there.
- A register access is a device access: device time is brought up to the instruction
  making it and the CPU's batch ends after it. A read command that moved bytes counts as one
  memory write, and RAM is marked as changed for code compiled from it.
- The machine's device reset calls `reset()`.

### 3.9 The guest's side (for reference)
`Guest/PVBlock/pvblock.c` is a loadable kernel server for NeXTSTEP 3.3 that offers the image
as a secondary whole-image block and raw device. It accepts the device only if magic is
$4D584244, ABI version is 1, sector size is 512, maximum transfer is at least 8192 and
sectors is between 1 and $3FFFFF. `Guest/PVBlock/root.c` is the block strategy that
GuestPatches' `PVKernel` and `SSDKernelPatch` put in place of the SCSI disk's. Both submit
at most one 8192-byte page per command, as a guest physical address (`pvblock.c` with
interrupts off); write LBA, address, length, then the command; and take the command as failed
unless status reads 0 and completed equals the length asked for.

### 3.10 The disk the guest starts from
The SSD converter puts the driver of `root.c` into the kernel on the SSD. A start from it uses one
image in two ways: as the SCSI disk, by which the ROM loads the kernel and the kernel reads the
label and serves the raw device `/dev/rsd0a`, and as the PV disk, by which the kernel's block
device reads and writes files. Both are the same file, so each sees at once what the other wrote.

Until 23 December 2026 the SCSI disk was a second file, `bootstrap.img`, and the raw device was
that file's. NeXTSTEP checks its disk at startup through the raw device: it found the untouched
bootstrap clean, whatever state the SSD was in, and went on to use the SSD unrepaired. MacXT's own
first aid saw to it before a Start, but not before a Reset or a restart after a crash. Measured
with eight hard stops each (NEXTSTEP 3.3): 213 faults on the SSD with a bootstrap, 1 (the summary)
on one that is its own. NEXTSTEP 3.3 and OPENSTEP 4.2 repair it and restart by themselves.

What was tried and left out: flushing in the background. The kernel flushes after every write it
waits for, 6,100 times when 50 MB of files are unpacked; but flushes in the background held up
the writes to the same file, and even without any flush the unpacking took as long.

---

## Part 4 — Test files

| Test | Behaviour pinned |
|---|---|
| `pvTransfersPreserveSnapshotsAndBoundaries` | 512, 4096 and 65536-byte writes then reads at unaligned RAM offsets: image contents, the bytes on either side in RAM, a retained copy of RAM unchanged, totals 70144 bytes each way. |
| `pvRejectedTransfersLeaveRAMAndDiskUnchanged` | Read-only write gives `readOnly`; seven bad ranges give `invalidRange` with completed 0; command 9 gives `invalidCommand`; RAM, image and counters unchanged. |
| `pvShortReadReportsPartialCompletionAndPreservesSnapshot` | Image truncated to 700 bytes after opening: a 1024-byte read gives `ioError`, completed 700, the 700 bytes in RAM, nothing beyond. |
| `pvTransfersGoThroughMemoryInPieces` | 3.5 with a `map`: a read and a write over two pieces, memory that is not there, a piece outside RAM, an image that ends in the second piece. |
| `pvSharedRAMWriteBenchmark` | Opt-in (`MACXT_PV_WRITE_BENCHMARK=1`): 64 KiB writes from 8 MiB of RAM with and without another owner of the array; checksum 63700. |
| `pvBlockDescribesItselfAndForgetsATransferOnReset` | `base`, `registerBytes`; registers 0–20 of a 256-sector writable image; registers after a write and a flush; `reset()` clears LBA, address, length, status and completed but not the counters. |
| `pvBlockRejectsInvalidTransfersWithoutChangingDiskOrRAM` | Eight bad LBA, address and length combinations for commands 1 and 2; command 99; a second writable device on the image is refused. |
| `pvBlockReadOnlyAndImageValidation` | Read-only: write refused, register 20 reads 0, a writable device refused meanwhile; a 513-byte file and `/dev/null` are refused. |
| `pvBlockReadsPassThroughTheTransform` | The transform gets exactly the bytes of a completed read, in place; not for a write, a flush or refused reads; the image keeps the guest's bytes; a short read hands over only what arrived; nil removes it. |

The machine's side (3.8) is tested in the root tests: `pvBlockBusReadWriteFlushAndReset`,
`pvBlockReadsThroughTheBusGetTheGuestPatches` (`Tests/MacXTTests/PVBlockTests.swift`) and
the PV part of `Tests/MacXTTests/DimensionScreenTests.swift`.

## Part 5 — Not modelled
Interrupts, queued or asynchronous commands, transfers longer than 65536 bytes, sector sizes
other than 512, partitions, images that are not regular files, and any timing: a command
takes no device time.
