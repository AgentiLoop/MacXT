# GuestPatches — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTPlus/GuestPatches/` (library product `GuestPatches`):
changes MacXT makes to what the guest loads or has loaded (ROM image, code coming off a
disk, a kernel in main memory) so that NeXT's software runs on a machine that differs from
NeXT's. None of it writes a disk image or a ROM file.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Status: **partial.** Part 3 specifies `BoardClock`, which joined the module with this
document. The other four files were moved here earlier without a specification of their own;
Part 1 says where each is described today and what is still to be written.

Scope of evidence for `BoardClock`: `BoardClock.swift` as it stood in MacXTCore (MacXT HEAD
3f04bd6) and its caller in `NeXTMachine.swift` (same commit).
Manual: none of these patches comes from a manufacturer's manual: they are MacXT's own, and
are marked **[compat]**. Two kinds of outside fact are used and named where they appear:
the layout of Mach's `struct machine_slot` (`<mach/machine.h>`), and byte patterns found in
the NeXTSTEP 3.3 and OPENSTEP 4.2 kernels, which are facts about third-party binaries and
are reproduced exactly.

Notation: `$` = hexadecimal; guest memory is big-endian; "RAM offset" = a byte index into
the machine's main memory, whose first byte is at guest physical address `ramBase`.

---

## Part 1 — File inventory

| File | Lines | Responsibility | Specified in |
|---|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `GuestPatches` and test target `GuestPatchesTests` of `Packages/MacXTPlus/Package.swift` (tools 6.0, macOS 14+). Depends on Foundation and CryptoKit only. | — |
| `LICENSE` | 21 | MIT licence. | — |
| `NOTICE.md` | 3 | Where the code came from. | — |
| `PROVENANCE.json` | 7 | `BoardClock.swift`'s origin and SHA-256. | — |
| `Sources/GuestPatches/BoardClock.swift` | 59 | `BoardClock`: the board speed a running kernel reports. | Part 3 of this document. |
| `Sources/GuestPatches/HDScreen.swift` | 280 | `HDScreen`: 1920 × 1080 on the CPU boards (video memory size, ROM display description, early globals, kernel patches). | MacXT `CLEANROOM_SPEC.md` 3.9 (the repository's top-level document). |
| `Sources/GuestPatches/StringTableFix.swift` | 42 | `StringTableFix`: OPENSTEP 4.2's graphical boot panel. | Its source comments only; a section here is still to be written. |
| `Sources/GuestPatches/PVKernel.swift` | 91 | `PVKernel`: a kernel file whose SCSI disk block strategy goes to the PV disk. | Its source comments only; still to be written. The device it drives is specified in `../PVBlock/CLEANROOM_SPEC.md`. |
| `Sources/GuestPatches/SSDKernelPatch.swift` | 111 | `SSDKernelPatch`: the same change made to a loaded kernel in RAM. | Its source comments only; still to be written. |
| `Tests/GuestPatchesTests/BoardClockTests.swift` | 72 | Swift Testing; see Part 4. | — |
| `Tests/GuestPatchesTests/GuestPatchesTests.swift` | 28 | Swift Testing: one or two checks each of `HDScreen`, `PVKernel`, `SSDKernelPatch`, `StringTableFix`. | — |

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

## Part 5 — Not modelled
Kernels other than the two named, a second processor slot, and any speed that does not fit
one byte.
