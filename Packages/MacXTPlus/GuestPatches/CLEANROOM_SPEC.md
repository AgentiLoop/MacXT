# GuestPatches — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTPlus/GuestPatches/` (library product `GuestPatches`):
changes MacXT makes to what the guest loads or has loaded (ROM image, code coming off a
disk, a kernel in main memory) so that NeXT's software runs on a machine that differs from
NeXT's. None of it writes a disk image or a ROM file.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Status: every file is specified. Parts 2–5 are `BoardClock`, which joined the module with this
document; Part 6 is `StringTableFix`, Part 7 `PVKernel` and Part 8 `SSDKernelPatch`, written
later from the code as it stood at MacXT e66237c. `HDScreen` is specified with the machine it
changes (MacXTMachine `CLEANROOM_SPEC.md` 3.9). Part 9 is `PatternSieve`, the search the others
share, and Part 10 `ProcessorName`. Part 1 says which part governs which file.

Scope of evidence for `BoardClock`: `BoardClock.swift` as it stood in MacXTCore (MacXT HEAD
3f04bd6) and its caller in `NeXTMachine.swift` (same commit). For Parts 6–8: the three source
files, this module's tests, the application's tests named in each part, and
`Guest/PVBlock/root.c` (the C source of the driver Part 7 embeds).
Manual: none of these patches comes from a manufacturer's manual: they are MacXT's own, and
are marked **[compat]**. The outside facts they use are named where they appear: the layout
of Mach's `struct machine_slot` (`<mach/machine.h>`); the Mach-O file layout of NeXT's
`<mach-o/loader.h>` and `<mach-o/nlist.h>`; BSD's `struct buf` and block device switch
(`<sys/buf.h>`, `<sys/conf.h>`); Motorola's instruction encodings (M68000 Family Programmer's
Reference Manual) for the few instructions written out; and byte patterns, symbol names and
hashes of the NeXTSTEP 3.3 and OPENSTEP 4.2 binaries, which are facts about third-party
files and are reproduced exactly. No byte of NeXT's code is distributed: the patterns are
searched for, and what replaces them is MacXT's.

Notation: `$` = hexadecimal; guest memory is big-endian; "RAM offset" = a byte index into
the machine's main memory, whose first byte is at guest physical address `ramBase`.

---

## Part 1 — File inventory

| File | Lines | Responsibility | Specified in |
|---|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `GuestPatches` and test target `GuestPatchesTests` of `Packages/MacXTPlus/Package.swift` (tools 6.0, macOS 14+). Depends on Foundation and CryptoKit only. | — |
| `LICENSE` | 21 | MIT licence. | — |
| `NOTICE.md` | 3 | Where the code came from. | — |
| `PROVENANCE.json` | 29 | Each source file's origin and SHA-256. | — |
| `Sources/GuestPatches/BoardClock.swift` | 59 | `BoardClock`: the board speed a running kernel reports. | Part 3 of this document. |
| `Sources/GuestPatches/HDScreen.swift` | 314 | `HDScreen`: 1920 × 1080 on the CPU boards (video memory size, ROM display description, early globals, kernel patches). | MacXTMachine `CLEANROOM_SPEC.md` 3.9 (`Packages/MacXTMachine`). |
| `Sources/GuestPatches/StringTableFix.swift` | 44 | `StringTableFix`: OPENSTEP 4.2's graphical boot panel. | Part 6. |
| `Sources/GuestPatches/PVKernel.swift` | 95 | `PVKernel`: a kernel file whose SCSI disk block strategy goes to the PV disk. | Part 7. The device it drives is specified in `../PVBlock/CLEANROOM_SPEC.md`. |
| `Sources/GuestPatches/SSDKernelPatch.swift` | 115 | `SSDKernelPatch`: the same change made to a loaded kernel in RAM. | Part 8. |
| `Sources/GuestPatches/PatternSieve.swift` | 76 | `PatternSieve` (internal): any of several byte patterns in one pass. | Part 9. |
| `Sources/GuestPatches/ProcessorName.swift` | 36 | `ProcessorName`: the 68040 names of the shared library, 68060 on that core. | Part 10. |
| `Tests/GuestPatchesTests/PatternSieveTests.swift` | 48 | Swift Testing; see 9.3. | — |
| `Tests/GuestPatchesTests/ProcessorNameTests.swift` | 17 | Swift Testing; see 10.3. | — |
| `Tests/GuestPatchesTests/BoardClockTests.swift` | 72 | Swift Testing; see Part 4. | — |
| `Tests/GuestPatchesTests/GuestPatchesTests.swift` | 28 | Swift Testing: one or two checks each of `HDScreen`, `PVKernel`, `SSDKernelPatch`, `StringTableFix`; see 6.4, 7.6, 8.5. | — |
| `Tests/GuestPatchesTests/KernelFileTests.swift` | 52 | Swift Testing: what Parts 7 and 8 refuse; see 7.6, 8.5. | — |
| `Tests/GuestPatchesTests/StringTableFixTests.swift` | 56 | Swift Testing: Part 6; see 6.4. | — |

---

## Part 2 — Public interface of `BoardClock` (must match exactly)

`public enum BoardClock` (no cases)

| Member | Behaviour |
|---|---|
| `public struct Change: Equatable` | What to store in RAM. |
| `Change.slot: Int` | RAM offset of `machine_slot[0]`. |
| `Change.bytes: [Int]` | The RAM offsets to store `megahertz` at: `cpu_clk`, then `slot` + $1F, in that order. |
| `Change.megahertz: UInt8` | The speed to store. |
| `public static func change(in ram: UnsafeRawBufferPointer, ramBase: UInt32, board: Int, running: Int, reported: Int?) -> Change?` | 3.3. Reads only. |

The 2 MiB search window (3.3) is an internal constant.

---

## Part 3 — Detailed behaviour of `BoardClock` **[compat]**

### 3.1 Why
A NeXT board ran its 68040 at 25 MHz, a Turbo board at 33 MHz (M68K `M68KClock`: "NeXT
Computer, NeXTcube and NeXTstation" at 25 MHz, "NeXTstation Turbo" at 33 MHz). MacXT gives
the guest the instructions of a 50 MHz board, or of a 66 MHz one for Turbo boards
(`NeXTBus.cpuFrequencyMHz`), while the kernel still reads the speed code of the real
board. The kernel therefore records 25 or 33 MHz, and `hostinfo` and the Workspace show that
speed. Once the kernel has recorded it, MacXT changes the two places it is kept, in RAM, to
the speed it runs. Nothing on disk is written, and a kernel that has not recorded a speed is
left alone.

### 3.2 What the kernel keeps, and how it is found
Both supported kernels (NeXTSTEP 3.3, OPENSTEP 4.2) keep the board's speed in megahertz in
two places:

- **`cpu_clk`**, one byte. Its address is taken from the kernel's own code: `m68k_init`
  contains `eori.w #4,d0; lea table,a0; move.b 3(a0,d0.l*4),cpu_clk.l`, that is the bytes
  `0A 40 00 04 41 F9`, four bytes of `table`'s address, `13 F0 0C 03`, and then the four
  bytes of `cpu_clk`'s absolute address.
- **`machine_slot[0].clock_freq`**, a 32-bit integer at offset $1C of the first
  `struct machine_slot` (Mach `<mach/machine.h>`: `is_cpu`, `cpu_type`, `cpu_subtype`,
  `running`, three `cpu_ticks`, `clock_freq`, each 4 bytes). The slot of the boot processor
  begins with the sixteen bytes `00 00 00 01 00 00 00 06 00 00 00 02 00 00 00 01`: is a CPU,
  type 6 (MC680x0), subtype 2 (MC68040), running.

### 3.3 change(in ram, ramBase, board, running, reported)
Let window = the smaller of RAM's size and $200000 (2 MiB); nothing at or beyond it is read.
`board` is the real board's speed (25 or 33), `running` the speed to report (50 or 66).

1. If `reported` is given, `reported` + $20 ≤ window, and the four bytes at `reported` +
   $1C are `00 00 00 running`: return nil (already done).
2. code := the offset of the first occurrence, lying wholly inside the window, of
   `0A 40 00 04 41 F9`. None: nil. Require code + 18 ≤ window and the four bytes at code +
   10 to be `13 F0 0C 03`; else nil. (Only the first occurrence is tried.)
3. clock := the big-endian long at code + 14, minus `ramBase`. Require 0 ≤ clock < window;
   else nil.
4. slot := the offset of the first occurrence inside the window of the sixteen slot bytes
   of 3.2. None, or slot + $20 > window: nil.
5. Require the byte at clock to equal `board` and the four bytes at slot + $1C to be
   `00 00 00 board`; else nil. (The kernel has not stored the speed yet, or is not this
   board's kernel.)
6. Return Change(slot, bytes [clock, slot + $1F], megahertz `running`).

RAM is not changed by this function; an empty RAM gives nil.

### 3.4 How the machine uses it (MacXT `NeXTBus.reportBoardClock`, `NeXTMachine`)
Every 1,000,000 instructions, and so again after a reboot, when the new kernel stores the
real board's speed once more, the machine asks for the change with `ramBase` $04000000,
`board` 33 on a Turbo board and 25 otherwise, `running` 66 or 50, and `reported` the slot
of the last change it made (none at first). If there is a change it stores `megahertz` at
each offset of `bytes` and remembers `slot`. Main memory is written only then, so asking
does not disturb code compiled from RAM.

---

## Part 4 — Test file (`BoardClockTests.swift`)

| Test | Behaviour pinned |
|---|---|
| `boardClockChangesBothPlacesTheKernelKeepsTheSpeed` | 25 → 50 and 33 → 66: the change names `cpu_clk` and slot + $1F; once stored, asking with the slot gives nil; after the kernel stores the board's speed again, the same change is given again. |
| `boardClockWaitsUntilTheKernelHasStoredTheBoardsSpeed` | nil for RAM without a kernel, empty RAM, a kernel with both places still zero, only one place set, or another board's speed. |
| `boardClockNeedsTheWholeInstructionAndAClockInsideTheWindow` | nil when the `move.b` bytes differ, when `cpu_clk` lies below RAM or at 2 MiB, and when the kernel lies beyond the first 2 MiB; the window is $200000. |

## Part 5 — Not modelled (`BoardClock`)
Kernels other than the two named, a second processor slot, and any speed that does not fit
one byte.

---

## Part 6 — `StringTableFix` **[compat]**

### 6.1 Why
OPENSTEP 4.2's graphical startup shows a panel drawn by its program `fbshow`, which reads
its texts from `Bootstrap.strings`. System.framework's `-[NXStringTable readFromStream:]`
there, on a line that is a key alone (`"key";`), copies the key to a destination that is
still nil (`strcpy(NULL, key)`). The kernel answers that store with SIGBUS, `fbshow` dies
and the panel never appears. NEXTSTEP 3.3's library gives such a line its key as its value.
MacXT makes OPENSTEP's code do the same, as the code comes off a disk: only the bytes read
into the guest change, never the disk image.

Where the instructions are in OPENSTEP 4.2's System.framework (version B: the sequence at
$05086AEE, `_NXCopyStringBuffer` at $0507759C) is a fact of that binary; the fix depends on
the distance between the two and applies wherever the twenty bytes below are found.

### 6.2 Public interface (must match exactly)

`public enum StringTableFix` (no cases)

| Member | Behaviour |
|---|---|
| `@discardableResult public static func apply(to bytes: UnsafeMutableRawBufferPointer) -> Int` | 6.3, in place. Answers how many copies were fixed. |
| `public static func apply(to data: inout Data)` | The same on the bytes of `data`; the count is not returned. |

### 6.3 Behaviour
The pattern, 20 bytes:

    60 10                 bra.b   (over the copy)
    2F 2E FF FC           move.l  -4(a6),-(a7)      the key
    2F 2E FF F8           move.l  -8(a6),-(a7)      the destination, nil
    61 FF 00 02 24 C4     bsr.l   _strcpy
    50 4F                 addq.w  #8,a7
    72 3B                 moveq   #';',d1

Search the buffer from its start for the pattern. At each place found, bytes 2–17 of it
(sixteen bytes) become

    2F 2E FF FC           move.l  -4(a6),-(a7)      the key
    61 FF FF FF 0A A6     bsr.l   _NXCopyStringBuffer
    2D 40 FF F8           move.l  d0,-8(a6)         value := the copy
    58 4F                 addq.w  #4,a7

and bytes 0–1 and 18–19 stay. The search goes on at the byte after the twenty, so copies do
not overlap. A buffer shorter than 20 bytes, or one without the pattern, is left as it is
and the answer is 0. Nothing else is looked at: not the file, the system version or where
in memory the bytes will lie.

(The new `bsr.l` is four bytes earlier than the old one and its target is $F55A bytes below
its own extension word; with the sequence at $05086AEE that is $0507759C.)

How the machine uses it: MacXTMachine `CLEANROOM_SPEC.md` 3.13, item 1 — on every buffer a
SCSI target or the PV disk hands to the guest.

### 6.4 Tests
`GuestPatchesTests.swift`: `stringTableFixLeavesOtherBytesAlone` (64 bytes of $4E unchanged).
`StringTableFixTests.swift` of this module: `fixKeepsTheFourOuterBytesAndCounts` (one copy:
the sixteen new bytes between the four kept ones, answer 1; a second call finds nothing),
`copiesAreFoundOneAfterAnother` (three copies back to back, answer 3),
`shortAndPartBuffersAreLeft` (19 bytes of the pattern; an empty buffer; the pattern cut at
the buffer's end) and `dataAndBufferFormsAgree`. The application's `Tests/MacXTTests/StringTableFixTests.swift`:
`stringTableFixReplacesStrcpyOfNullWithACopy` (two copies in one buffer, each between two
other bytes, become the bytes of 6.3; the displacement reaches $0507759C) and
`stringTableFixLeavesOtherBytesAlone` (the first sixteen bytes of the pattern with one byte
different are unchanged).

### 6.5 Not modelled
A pattern that lies across the end of one buffer and the start of the next is not seen
(each read is fixed on its own). Other versions of the framework, whose bytes differ, are
left alone.

---

## Part 7 — `PVKernel` **[compat]**

### 7.1 What it is
MacXT's PV disk (`../PVBlock/CLEANROOM_SPEC.md`) is not a SCSI disk, and NeXT's kernels have
no driver for it. `PVKernel.patched` takes the file of a NeXTSTEP 3.3 or OPENSTEP 4.2 kernel
and answers a copy in which the SCSI disk's *block* strategy routine is replaced by a
driver for the PV disk, so that the root filesystem is read and written through it. The
SCSI disk's own routine stays in the kernel, and so does the raw (character) device, which
tools such as `fsck` use. The application's SSD converter writes the answer into
the SSD, which is the SCSI disk and the PV disk at once (`../PVBlock/CLEANROOM_SPEC.md`, 3.10); `SSDKernelPatch` (Part 8) takes its driver from it.

### 7.2 Public interface (must match exactly)

`public enum PVKernel` (no cases)

| Member | Behaviour |
|---|---|
| `public struct Failure: Error, LocalizedError` | `public let message: String`; `errorDescription` is the message. Its initialiser is internal. |
| `public static func patched(_ original: Data) throws -> Data` | 7.4. `original` is not changed. |

Internal, for the tests: `static let strategy: Data`, the driver's 302 bytes (7.5).

### 7.3 The file layout relied on
All numbers in a kernel file are big-endian 32-bit words unless a width is given. From
NeXT's `<mach-o/loader.h>` and `<mach-o/nlist.h>`:
- The number of load commands is the word at file offset 16; the first command is at 28;
  each begins with its kind (word 0) and its size in bytes (word 4), and the next follows it.
- Kind 1 is a segment: name in the 16 bytes at +8 (padded with zero bytes), address in
  memory at +24, size in memory at +28, file offset at +32, size in the file at +36.
- Kind 2 is the symbol table: file offset of the records at +8, their number at +12, file
  offset of the names at +16.
- A symbol record is 12 bytes: offset of its name among the names (word 0), type (byte 4),
  value (word 8). Only records whose type has all of bits $0E set (defined in a section)
  are used; the name is the bytes up to the next zero byte; of two records with one name the
  later counts.

From the two kernels themselves: the block device switch `_bdevsw` is an array of 24-byte
entries whose strategy routine is the word at +8, and the SCSI disk is entry 6, so its
strategy is the word at `_bdevsw` + 152.

### 7.4 patched(original)
1. The SHA-256 of the whole file must be
   `f1c68dcb7e99e71c7ada5b1ca733b238b90ed337e8fb9512161e2a7120090ddb` (NeXTSTEP 3.3) or
   `9330f78076fe5074a04914369aa9d0923e6115c979f5b0144f18a7b0e71fb3a3` (OPENSTEP 4.2); else
   `Failure` "This kernel is not supported by the SSD converter. The original HD has not
   been changed." Everything below is exact because of this gate; it is not a way to change
   Mach-O files in general.
2. Find the first segment whose name begins `__DATA` and the first symbol table; without
   either, `Failure` "The kernel has no data segment or symbol table."
3. base := the largest (address + size in memory) of all segments: the first address after
   the kernel. The driver goes there. state := (base + 302 + 3) AND NOT 3, the address of
   the driver's one variable, a long after its 302 bytes of code.
4. Symbols needed, each `Failure` "Kernel symbol missing: <name>" if absent:
   `_kernel_pmap`, `_map_addr`, `_pmap_extract`, `_biodone`, `_bdevsw`, `_sdstrategy`.
5. The driver's code (7.5) is made ready for its address: the six words at offsets 40, 64,
   76, 176, 210 and 258 of it := state; the word at 132 := the address of `_kernel_pmap`;
   the three call displacements at 58, 138 and 288 := the address of `_map_addr`,
   `_pmap_extract` and `_biodone` respectively, minus (base + that offset).
6. With D the data segment's address in memory, F its file offset and S its size in the
   file: new size := state + 4 − D; extra := new size − S; slot := F + (`_bdevsw` − D) + 152.
   Unless the word at slot equals `_sdstrategy` and extra > 0: `Failure` "The kernel disk
   strategy does not match the supported layout."
7. The answer is the file with:
   - extra zero bytes put in at file offset F + S (the end of the data segment in the file:
     its zero-filled memory and the room for the driver become part of the file);
   - the symbol table's two file offsets (records, names) each raised by extra;
   - the data segment's size in memory and size in the file both := new size;
   - the 302 bytes of driver at file offset F + (base − D);
   - the word at slot := base.
   Nothing else changes; the state word is among the new zero bytes.

### 7.5 The driver
302 bytes of 68040 code, compiled from `Guest/PVBlock/root.c` with NeXTSTEP 3.3's own
compiler and kept in the source as base64; it is MacXT's code, not NeXT's. It is the block
strategy routine: called with a `struct buf` (`<sys/buf.h>`), it must do the transfer and
call `biodone`. What it does:

1. left := the buffer's byte count; residual := left. The first time, map the PV disk's
   registers: `map_addr($40000000, 64)`, remembered in the state word.
2. Fail unless: the registers are mapped; their first word is $4D584244; the block number
   is not negative; left is a multiple of 512; and the buffer is not a raw transfer from a
   user process (`B_PHYS` without `B_KERNSPACE`).
3. sector := block number × 2 + 320. (The driver takes one of the kernel's blocks to be two
   of the image's 512-byte sectors, and the filesystem to begin 320 sectors into the image:
   the application's converter accepts only a disk with its filesystem at byte 163840.)
4. While left > 0: physical := `pmap_extract(kernel_pmap, address)`; fail if it is 0 or not
   a multiple of 512. n := the bytes to the end of that 8192-byte page, at most left. Write
   the registers LBA := sector, address := physical, length := n, then command := 1 for a
   read (`B_READ`) or 2 for a write. Fail unless status then reads 0 and completed reads n.
   left −= n, address += n, sector += n / 512, residual := left.
5. After a write that is not asynchronous (`B_ASYNC` clear): command := 3 (flush); fail
   unless status reads 0.
6. `biodone`. On failure first: error := `EIO`, flag `B_ERROR` set.

Interrupts are not used: each command is complete when the register write returns (PVBlock
3.4). One disk only: the routine does not look at the unit, so no other SCSI hard disk may
be attached to a machine started this way.

### 7.6 Tests
`GuestPatchesTests.swift`: `pvKernelRefusesAnUnknownKernel` (4096 zero bytes: `Failure`).
`KernelFileTests.swift`: `pvKernelNamesWhatItRefuses` (the message of step 1, for an empty
file, a file of zeros and a file with a Mach-O header but another hash; the input is not
changed) and `driverIsTheSizeTheSpecificationGives` (302 bytes from `link` to `rts`, with the ten
places of step 5 where 7.4 has them). The application's `Tests/MacXTTests/SSDConverterTests.swift`
has `ssdConverterRejectsUnknownAndTruncatedKernels`. The steps after the gate need one of
the two kernels, which are NeXT's and not in the repository: they run only in the
application's opt-in `ssdConverterRealImage` (a real system disk named by
`MACXT_CONVERTER_HD`).

### 7.7 Not modelled
Any other kernel; more than one disk; partitions (one filesystem at sector 320); errors
other than `EIO`.

---

## Part 8 — `SSDKernelPatch` **[compat]**

### 8.1 What it is
The change of Part 7 made to a kernel already loaded in main memory instead of to its file:
an experiment, set only by tests (MacXTMachine `CLEANROOM_SPEC.md` 3.13, item 4), with which
an unconverted disk's kernel can be given the PV driver after the ROM has loaded it. No
file and no disk is written. The driver is not put after the kernel's data as in Part 7;
it replaces the body of a routine the kernel does not use, `_revarpinput` (532 bytes in both kernels, referred to by no code or data
of either; its page, unlike the startup code's, is never given back to the system).

### 8.2 Public interface (must match exactly)

`public struct SSDKernelPatch`

| Member | Behaviour |
|---|---|
| `public enum Failure: Error { case layout, loadedKernelMismatch }` | 8.3, 8.4. |
| `public init(kernel: Data, ramBase: Int) throws` | 8.3. `kernel` is the file of the kernel that will be running; `ramBase` the guest address of the first byte of the RAM later given to `installIfReady`. |
| `public private(set) var installed: Bool` | false until 8.4 has stored the driver. |
| `public mutating func reset()` | installed := false (the machine was reset: the kernel will be loaded again). |
| `public mutating func installIfReady(pc: UInt32, supervisor: Bool, ram: inout [UInt8], hasPV: Bool) throws` | 8.4. |

### 8.3 init(kernel, ramBase)
1. P := `PVKernel.patched(kernel)`; its failures pass through (so only the two kernels of 7.4
   are accepted).
2. Read the kernel file as in 7.3: the `__TEXT` and `__DATA` segments (names compared
   whole), the symbol table and the symbols. Any of the three missing: `Failure.layout`.
3. A *routine* named N is the addresses from the symbol N up to the next higher value of
   any symbol; N must lie in the text segment and the routine must end within it, else
   `Failure.layout`. `_sdstrategy` and `_bdevsw` must exist, else `Failure.layout`.
4. Remember:
   - the donor: the routine `_revarpinput`, and its bytes from the kernel file (text
     segment's file offset + its address − the segment's address);
   - the four *ready* routines: `_main`, `_configure`, `_setconf`, `_vfs_mountroot`;
   - the slot: address `_bdevsw` + 152; the address of `_sdstrategy`.
5. The driver comes from P: its address there, B, is the word P holds at the slot's place in
   the file; its state word's address, T, is the word at offset 40 of its code. Take the
   T + 4 − B bytes from B (the code, the padding and the state word). If they are more than
   the donor's bytes: `Failure.layout`.
6. Move it to the donor's address A: the words at 40, 64, 76, 176, 210 and 258 := A + (T −
   B); the three call displacements at 58, 138 and 288 += B − A; the word at 132 stays; the
   state word (at T − B) := 0.

### 8.4 installIfReady(pc, supervisor, ram, hasPV)
1. Nothing happens unless the patch is not installed, `supervisor` is true and `pc` lies in
   one of the ready routines. (The kernel is then loaded and running its own start-up, and
   the root filesystem is not yet mounted.)
2. Then all of these must hold, else `Failure.loadedKernelMismatch` and RAM is unchanged:
   `hasPV` (a PV disk is attached); the donor and the slot lie inside `ram` (addresses less
   `ramBase`); RAM at the donor equals the donor's bytes from the file; the word in RAM at
   the slot equals the address of `_sdstrategy`.
3. Store the driver's bytes at the donor's address (the rest of the donor stays), store
   the donor's address at the slot, installed := true.

### 8.5 Tests
`GuestPatchesTests.swift`: `pvKernelRefusesAnUnknownKernel` (the initialiser throws for 4096
zero bytes). `KernelFileTests.swift`: `ssdKernelPatchPassesOnTheKernelGate` (the error is
`PVKernel.Failure`, whatever `ramBase`). The application's
`Tests/MacXTTests/SSDKernelPatchTests.swift`: `ssdKernelPatchRejectsUnknownKernel`, and the
opt-in `ssdKernelPatchRealBoot` (a real system disk named by `MACXT_RUNTIME_SSD_HD`), which
expects the patch to install, no kernel panic, the desktop to appear, bytes read and
written through the PV disk, a machine reset to clear `installed`, and the kernel file on
the disk to be unchanged.

### 8.6 Not modelled
As Part 7; and a kernel that has changed the donor or the slot before a ready routine runs
is refused, not adapted to.

---

## Part 9 — `PatternSieve` (internal)

### 9.1 Why it finds everything
A pattern of n bytes, wherever it lies, covers a whole 4-byte word on every grid with a step of
at most n − 3 bytes. With `step` the largest power of two that is at most n − 3 for the shortest
pattern, exactly one word of the grid begins in the first `step` bytes of each occurrence. So one
word in every `step` bytes of memory is looked at (16 for the names and the string table's
twenty bytes, 4 for the kernel patterns, the shortest of which has eight), for all patterns at
once, and each occurrence is met exactly once.

### 9.2 Behaviour
- `init(patterns)`: at least one, each of four bytes or more. For each pattern its first `step`
  words go into a table of 4,096 slots chosen by a multiplicative hash; words that share a slot
  are chained.
- `search(memory, found)`: for each grid word whose slot is not empty, each chained word equal
  to it gives a pattern and a start; if the whole pattern lies inside `memory` and matches there,
  `found(pattern, offset)` is called. False ends the search. Occurrences may overlap and come in
  no promised order; a caller that needs one sorts. `found` may change memory at that place only.
- `finds(in:)`: whether there is any.

`StringTableFix` relies on its pattern not being able to overlap itself (its first byte, $60,
occurs in it once). `HDScreen.extendKernel` asks one sieve for all its patterns (one for the
turbo boards, one for the others; they do not depend on the screen's size) over each range
widened by the longest pattern; only if any is there does each edit go over memory in its turn,
since what one edit writes the next may look at.

### 9.3 Tests
`sieveFindsEveryPlaceExactlyOnce`: against a comparison at every byte, for five sets of patterns
(among them one that overlaps itself and three that share words), each at every alignment, cut by
either end, and with one byte wrong; memories shorter than a word.

---

## Part 10 — `ProcessorName` **[compat]**

### 10.1 Why
The kernel records only `cpu_subtype` 2 (MC68040); the name programs show comes from two tables
in the text of `/usr/shlib/libsys_s.B.shlib`, whose pages every process shares. On the MC68060
core their digit is changed in RAM. The subtype and the "m68040" architecture names stay.

### 10.2 Behaviour
`digits(in ram)`: in ascending order, the offset of the '4' of "68040" in every occurrence of
`MC680x0␀68030␀68040␀VAX` (byte 17) and `Motorola 68040␀␀Motorola 68030` (byte 12). Reads only.
`replacement` is '6'. A changed table no longer matches. When the machine asks: MacXTMachine
`CLEANROOM_SPEC.md` 3.13, item 5.

### 10.3 Tests
`processorNameFindsBothTablesAnywhereInRAM`; the application's `BankedProcessorNameTests.swift`.
