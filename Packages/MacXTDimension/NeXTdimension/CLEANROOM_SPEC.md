# NeXTdimension — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTDimension/NeXTdimension/` (library product `NeXTdimension`): the
NeXTdimension NextBus board — its address map, main and video memory, the control registers
its guests use, Bt463 RAMDAC wiring, its ROM, the slot's interface chip registers, picture
extraction, screen-size support, the `Dimension` wrapper that runs the board's i860 in step
with machine time, including idle-loop skipping, and (since the reorganisation of MacXTCore)
the board as its host sees it: its host addresses, the pace kept between the two processors
and the machines it cannot be fitted to (sections 3.14–3.16, `DimensionSlot.swift`); and the
byte lanes between the board's memory and its i860 (section 3.17), which the `I860` package
relies on and its manual does not describe.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: the screen patches, the pace, the idle skipping and the byte lanes (3.10,
3.11, 3.13, 3.15 to 3.17) were derived by reading the source and test files of the package
(MacXT HEAD 5ea962c). The i860 core is the external `I860` package (`../../../I860`, specified
in its own `Documentation/Clean-room-specification.md`); the RAMDAC is `Bt463RAMDAC` (its own
`CLEANROOM_SPEC.md`). Policy choices are marked **[compat]**.

The board itself (3.1 to 3.9, 3.12 and 3.14) was re-derived in December 2026. No NeXT manual
for the NeXTdimension is held. Each rule there says what it rests on:

- **[NBIC]** NeXT, *NextBus Interface Chip Specification* (1990; held), chapters 1 and 4, and
  the NeXTbus chapter of NeXT's *Writing Loadable Kernel Servers* (NeXTSTEP 3.3 Developer
  documentation): the slot's two address ranges and the registers in the last bytes of the
  slot space;
- **[driver]** the code of NeXT's 68k kernel driver for the board (`ND_MachDriver_reloc` in
  `NeXTdimension.psdrvr`, NeXTSTEP 3.3), disassembled: what it maps, compares and writes;
- **[measured]** what the board's ROM (version 43), NeXT's i860 kernel and the driver were
  seen to read and write, and what happened with a rule left out: Part 6;
- **[assumed]** where none of these settles it, with what was assumed.

The video I/O chips, the JPEG path and video DMA are not modelled.

Notation: all multi-byte memory is big-endian. "Board address" = an address within
$F0000000–$FFFFFFFF: the i860's own, and what the host's board space ($2xxxxxxx for slot 2)
and slot space ($F2xxxxxx, last 16 MiB) become (3.14).

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTdimension` and test target `NeXTdimensionTests` of `Packages/MacXTDimension/Package.swift` (tools 6.0, macOS 14+). Depends on `I860` (package `I860`), `Bt463RAMDAC` (package `MacXTChips`), `GuestScreen` (package `MacXTHost`). |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; where each source file comes from (none is clean-room); hashes. |
| `Sources/NeXTdimension/Dimension.swift` | 247 | `DimensionBoard` (conforms to `I860Bus`): state, the two memory blocks (zeroed 64 MiB main memory and video memory, shared by board copies), address decode, control registers, the 512 bytes at $FF000000, RAMDAC wiring, ROM, slot chip registers, picture conversion. |
| `Sources/NeXTdimension/DimensionExecution.swift` | 215 | `Dimension` class: board + `I860`, machine-time advance, the display's vertical blanking, reset, idle-loop detection, kernel screen patch trigger. |
| `Sources/NeXTdimension/BoardMemory.swift` | 48 | `BoardMemory`: a zeroed block at a fixed address, shared by board copies, with its 1, 2 and 4 byte accesses. |
| `Sources/NeXTdimension/DimensionScreen.swift` | 72 | `DimensionBoard` extension: row pixels, video memory size, bank sizes, kernel patch, Window Server driver patch (for `Data` and for bytes in memory). Was `ScreenSize.swift` (108 lines) until `ScreenSize` itself moved to the `GuestScreen` module of `MacXTHost`. |
| `Sources/NeXTdimension/DimensionSlot.swift` | 112 | The board as its host sees it: `DimensionBoard`'s host address decode and host byte access, `DimensionUnfit`, `Dimension.fitted`, `DimensionPace` (3.14–3.16). |
| `Sources/.DS_Store` | 0 | Empty Finder metadata; no role. |
| `Tests/NeXTdimensionTests/DimensionTests.swift` | 227 | Swift Testing; see Part 4. |
| `Tests/NeXTdimensionTests/ScreenTests.swift` | 17 | Swift Testing; see Part 4. |
| `Tests/NeXTdimensionTests/DitherTests.swift` | 79 | Swift Testing: the 512 bytes of memory at $FF000000; see Part 4. |
| `Tests/NeXTdimensionTests/LaneTests.swift` | 118 | Swift Testing: section 3.17; see Part 4. |
| `Tests/NeXTdimensionTests/SlotTests.swift` | 153 | Swift Testing: sections 3.14–3.16; see Part 4. |
| `Tests/NeXTdimensionTests/WaitLoopTests.swift` | 119 | Swift Testing: section 3.13; see Part 4. |
| `Tests/NeXTdimensionTests/DimensionBenchmarkTests.swift` | 59 | Swift Testing: memory traffic checksum, opt-in benchmark; see Part 4. |

From I860: protocol `I860Bus` — byte/word/long read and write, `readBootByte(at:)`,
`interruptRequest` (INT pin), `needsAttention` (makes `I860.run` return after the cycle that
set it). Class/struct `I860` members used: `init()`, `reset()`, `run(memory:instructions:)
-> Int` (executed count), `cycle(memory:)`, `stopped` (named `isHalted` before I860 9185b76), `executed: UInt64`,
`hasSameState(as:)`, control-register subscript (`[.dirbase]`, `[.epsr]`); it is a value
type (copied to snapshot state). What the processor asks of the bus for each of its own
addresses is section 3.17. From Bt463RAMDAC: `Bt463()`, `readByte(_ register: UInt32)
-> UInt8`, `writeByte(_:register:)` with registers 0–3 = address low, address high,
register, palette.

---

## Part 2 — Public interface (must match exactly)

### 2.1 `public struct ScreenSize: Hashable, Codable, Sendable`
No longer declared here: since the reorganisation it is `GuestScreen`'s (`Packages/MacXTHost/GuestScreen`,
with its own `CLEANROOM_SPEC.md`), which this module imports. Unchanged:
`init(width:height:)`; `let width, height: Int`; `static let standard` (1120 × 832), `static
let hd` (1920 × 1080), `static let all = [standard, hd]`; `name` = "W × H" (U+00D7 with
spaces); `option` = "WxH".

### 2.2 `public struct DimensionBoard: I860Bus`

| Member | Behaviour |
|---|---|
| `static let defaultBanks = [16, 16, 0, 0]` | MiB per bank: 16, or 0 for an empty one. |
| `static let videoRowPixels = 1152` | |
| `static func rowPixels(_ screen:) -> Int` | 1152 for standard, else screen width. |
| `static func videoMemoryBytes(_ screen:) -> Int` | The smallest power of two ≥ rowPixels × 4 × height + 16 and ≥ 4 MiB for the standard screen, ≥ 16 MiB for any other. Standard 4 MiB; hd, 2048 × 1280 and 1680 × 1280 16 MiB. |
| `static func banks(_ screen:) -> [Int]` | defaultBanks for standard, else [16, 16, 16, 16]. |
| `static let nbicID: UInt32 = 0xC000_0001` | |
| `let slot: Int`, `let screen: ScreenSize`, `let rowPixels: Int`, `let vramBytes: Int` | |
| `init(rom: Data, slot: Int = 2, banks: [Int] = defaultBanks, screen: ScreenSize = .standard)` | 3.1. |
| `var ram: [UInt8]` / `var vram: [UInt8]` | Copies (64 MiB / vramBytes). |
| `func withVideoMemory(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R` | Direct read-only view. |
| `func withMainMemory(_ body: (UnsafeMutableRawBufferPointer) throws -> R) rethrows -> R` | Direct mutable view. |
| `private(set) var vramWrites: Int` | Count of writes to video memory (wrapping). |
| `private(set) var activity: Int` | Wrapping counter of what the i860 could notice (3.9). |
| `private(set) var csr0: UInt32` | |
| `private(set) var vramControl: UInt32` | |
| `var resetRequested: Bool`; `var needsAttention: Bool` (= resetRequested) | |
| `var interruptRequest: Bool` | 3.4. |
| `var ndIRQ: Bool` | Control register 1 bit 0 set and the slot's interrupt mask set: the request the slot hands to the host (3.8, 3.14). |
| `var displayEnabled: Bool` | vramControl bit 0. |
| `mutating func resetRegisters()` | 3.1. |
| `mutating func displayBlank(_ blank: Bool)` | 3.4. |
| `readByte/readWord/longRead(at:)`, `writeByte/writeWord/writeLong(_:at:)` (all mutating) | 3.2–3.3. |
| `mutating func readBootByte(at:) -> UInt8` | 3.7. |
| `func nbicRead(_ register: UInt32) -> UInt8`; `mutating func nbicWrite(_ value: UInt8, _ register: UInt32)` | 3.8. |
| `static func rgba(vram: [UInt8], enabled: Bool, screen: ScreenSize = .standard) -> [UInt8]` | 3.10. |
| `mutating func describeScreenToKernel() -> Bool` | 3.11. |
| `static func describingScreen(_ screen:, inDriver data: inout Data)` | 3.11. |
| `static func describingScreen(_ screen:, inDriver bytes: UnsafeMutableRawBufferPointer)` | 3.11, on bytes where they lie (a disk read straight into guest memory). Same result as the `Data` form on a copy of them. |
| `@inlinable static func address(forHost address: UInt32) -> UInt32?` | 3.14. |
| `@inlinable static func isRegister(_ address: UInt32) -> Bool`; `@inlinable static func isSlotChip(_ address: UInt32) -> Bool` | 3.14. |
| `@inlinable mutating func hostByte(at address: UInt32) -> UInt8`; `@inlinable mutating func setHostByte(_ value: UInt8, at address: UInt32)` | 3.14. |

### 2.3 `public final class Dimension: @unchecked Sendable`

| Member | Behaviour |
|---|---|
| `var cpu: I860`, `var board: DimensionBoard` | |
| `var instructionsPerMicrosecond = 50` | |
| `init(rom: Data, slot: Int = 2, banks: [Int]? = nil, screen: ScreenSize = .standard)` | Board with banks ?? banks(screen); kernel-screen flag := screen ≠ standard; cpu.reset(). |
| `private(set) var kernelRefusesScreen: Bool` | |
| `@discardableResult func advance(nanoseconds: Int) -> Int` | 3.12. |
| `static let framePeriod`, `static let blankDuration` | 3.12: ⌊10^9 / 68⌋ = 14,705,882 ns and 1,000,000 ns. |
| `var nanosecondsToRetrace: Int` | Nanoseconds to the next start or end of a vertical blanking. |
| `func reset()` | board.resetRegisters(); cpu.reset(); kernel-screen flag := screen ≠ standard; idle false; nothing due; the watch at its start. Memory kept. |
| `private(set) var idleInstructions: Int`, `private(set) var idle: Bool` | |
| `@discardableResult func run(instructions count: Int) -> Int` | 3.13. |
| `func hostWillWrite()` | 3.13: call before the host's first write to an idle board. |
| `static func fitted(rom: Data, screen: ScreenSize = .standard, hasSlots: Bool) throws -> Dimension` | 3.16. |

Used from one thread at a time.

### 2.4 `public enum DimensionUnfit: Error, Equatable, Sendable`

Cases `noSlot` and `screenRefused` (3.16). No associated values, no description of its own:
the machine that catches one says what it means to the user.

### 2.5 `public struct DimensionPace: Sendable`

| Member | Behaviour |
|---|---|
| `init()` | Nothing owed: synced at 0, no carry, nothing passed over. |
| `@inlinable static var interval: Int` (32); `@inlinable static var busyBatch: Int` (512) | 3.15. |
| `private(set) var syncedAt: Int` | The host's instruction count at the last catch-up that was not refused. |
| `@inlinable func isDue(at instructions: Int) -> Bool` | instructions − syncedAt ≥ interval. |
| `mutating func passedOver(_ count: Int)` | Adds to the host instructions passed over as idle since the last catch-up. |
| `mutating func catchUp(_ board: Dimension, to instructions: Int, cyclesPerInstruction: Int, clockMHz: Int) throws -> Int?` | 3.15. Throws `DimensionUnfit.screenRefused`. |
| `@inlinable static func batchCap(_ board: Dimension?, idle: Bool, cyclesPerInstruction: Int, clockMHz: Int) -> Int` | 3.15. |

A value type: the machine keeps one beside its instruction counter and makes a new one at
reset.

---

## Part 3 — Detailed behaviour

### 3.1 Board construction and register reset

- Preconditions: exactly 4 banks, each 0 or 16.
- ROM := first 128 KiB of `rom`, zero-padded to 128 KiB (a private copy, never changed).
- Memory: 64 MiB main memory and vramBytes of video memory, both zero, allocated once and
  shared by copies of the board (allocation failure is fatal).
- Control registers 0 and 1 and the register at $2000 are 0; the slot's interrupt mask is
  clear; the 512 bytes at $FF000000 are zero; RAMDAC fresh; counters 0.
- resetRegisters() (the host's reset): control registers 0 and 1 and the register at $2000 :=
  0; the slot's interrupt mask clear; resetRequested := false. Kept: memory, the 512 bytes,
  RAMDAC. **[assumed]**: that the host's reset reaches the board at all is MacXT's choice; a
  guest that restarts is seen to reset the i860 itself first (6.3).

Control register 0 at 0: the earlier code started it at 2. NeXT's driver takes the board for
ready when bits 1 and 2 are both set [driver, 6.3]; the ROM sets both itself, and a start
from 0 gives the same traffic [measured, 6.5].

### 3.2 Address map

The i860 reaches the board at $Fxxxxxxx, and at $sxxxxxxx where s is the board's slot — its
own place on the NextBus, where the ROM reads $28000004 [measured, 6.2]. Its other addresses
are other slots: they read 0 and take nothing [assumed: the bus beyond the board is not
modelled]. The host's addresses arrive as $Fxxxxxxx (3.14). With B = the address in
$F0000000–$FFFFFFFF:

| B range | Region | Basis |
|---|---|---|
| $F8000000–$FBFFFFFF | main memory: four banks of 16 MiB, bank (B >> 24) AND 3; an empty bank reads 0 and takes nothing | [measured, 6.2: the ROM probes each bank, and with two fitted the driver reports "32 Mbytes of DRAM installed"] |
| $FE000000–$FEFFFFFF | video memory, index = B AND (vramBytes − 1): it repeats through the 16 MiB | [measured, 6.2: the ROM tests it at $FE800000, the kernel draws at $FE000000; without the repeat the ROM reports "VRAM test 1 failed at 0x2e800000"] |
| $FF000000–$FF0001FF | 512 bytes of memory | [measured, 6.2: the ROM's stack before it has tested the banks] |
| $FF200000, 4, 8, C | the RAMDAC's four registers (3.6) | [measured, 6.2] |
| $FF800000–$FF803FFF | control registers (3.4, 3.5): written as longs only; a narrower read has the bytes of the long it addresses [MacXT2] | [driver: it maps $4000 bytes at $sF800000] |
| everything else | reads 0, takes nothing | among these, read or written by the guests: the data path at $FF000300–$FF00036F (3.6), $FF400000 |

The ROM is not in this map: 3.7.

### 3.3 Access rules

| Region | Byte read | Word read | Long read | Writes (byte/word/long) |
|---|---|---|---|---|
| main memory | byte | BE word | BE long | stored |
| video memory | byte | BE word | BE long | stored; vramWrites += 1 |
| the 512 bytes | byte | BE word | BE long | stored |
| RAMDAC register at B | readByte(reg) | byte << 8 | byte << 24 | writeByte(byte / top byte of word / top byte of long, reg) |
| control registers | 0 | 0 | 3.4, 3.5 | byte/word ignored; long → 3.4, 3.5 |
| everything else | 0 | 0 | 0 | ignored |

An access that would run past the end of main memory, video memory or the 512 bytes reads 0
and is not stored. A RAMDAC register is the byte at its address, so a word or long there
carries it in its most significant byte; reg = (B >> 2) AND 3 = address low, address high,
register, palette. The guests use bytes at the four addresses only [measured, 6.2].

### 3.4 Control register 0, interrupts, blanking

A long at $FF800000 that the i860 and the host both read and write whole [measured]. A write
stores the value, but for bit 0 and bit $100, which stays as the board has it [MacXT2]. The bits with a known use:

| Bit | Use | Basis |
|---|---|---|
| $001 | written 1: resetRequested := true (the i860 starts again in its ROM, 3.13); the bit does not stay | [driver: writes 1, then waits until bits 1 and 2 are set; measured 6.3: it does so when the system shuts down] |
| $002 | set by the ROM; with $004 the driver's sign that the ROM is ready | [driver] |
| $004 | enables the host's interrupt of the i860 | [measured, 6.4] |
| $008 | the host's interrupt of the i860: the host sets it for each message, the i860 clears it | [measured, 6.4] |
| $040 | enables the blanking interrupt | [measured, 6.4] |
| $080 | set by the board when a vertical blanking begins; the i860 clears it by writing it 0 | [measured, 6.4] |
| $100 | the display is in its vertical blanking: set and cleared by the board | [measured, 6.4: without it the ROM reports "monitor disconnected"] |

The other bits are stored and read back. The guests write $010, $1000 and $8000, and the
kernel clears $400, which nothing here sets; nothing was seen to depend on them (6.4).

- interruptRequest (the i860's INT pin) = ($008 and $004 both set) or ($080 and $040 both
  set).
- displayBlank(true): bits $080 and $100 set; displayBlank(false): $100 cleared.

The earlier code also had a second, "video" blanking 60 times a second (bits $400 and $800,
enable $200) and a fourth pair ($020, enable $010). Nothing sets $020 or $200; without the
video blanking the guests behave the same (6.4), so neither is modelled.

### 3.5 The other control registers (longs; offset from $FF800000)

| Offset | Read | Write | Basis |
|---|---|---|---|
| $0010 | bit 0 only; bits 31–1 read 0 | only bit 0 is retained: the board's interrupt to the host (3.8); the i860 writes 1, the host writes 0 | [measured, 6.4, for writes of 0 and 1; assumed for the unused bits, following MacXT_pre2 `NeXTdimensionBoard.swift:133,146`. The measured traffic does not establish full-register storage.] |
| $0030 | $10 OR slot | ignored | [ROM version 43, `$FFFE08B4`–`$FFFE0950`, as MacXT2 reads it: bits 3–0 are the slot, with which the ROM addresses its own display memory; with bits 7–4 at 0 it does not read the options register at `$FF400000`. Measured: the driver reports bits 7–4 as "Memory Controller step". Step 1 is what real boards report (6.8); no manual describes the register; 0 and 3 were accepted too, 6.5] |
| $2000 | the register | stored. Bit 0: the picture is shown (`displayEnabled`) | [measured: the host writes 1 before it uses the board; the i860 writes 0 and 1] |
| other | 0 | ignored | the ROM writes 0 to $1000 and reads it once, and writes 1 to $3000; no other offset was seen (6.2) |

The earlier code stored a register at $0020 and sixteen at $1000–$10F0, two of them as one.
No guest reads or writes them.

### 3.6 Data path and RAMDAC

The ROM writes longs to $FF000300–$FF00033C, $FF000340, $FF000344, $FF000348, $FF000360 and
$FF000364, reads $FF000340 three times and $FF000360 some six thousand times (6.2). NeXT's
driver calls what lies behind $360/$364 the IIC bus ("IIC bus programming test (%d) failed at
IIC address 0x%02x") [driver]. None of it is modelled: the writes are taken and not kept, the
reads give 0. With $FF000360 reading 0 the bus is never busy, and with $FF000340 reading 0
the ROM goes on the same [measured, 6.5]. The earlier code kept these registers, gave four of
them values at reset and showed the bus busy for ten reads after a write.

The RAMDAC is the `Bt463RAMDAC` module's; the i860 and the host both write it. Its colours do
not reach the picture (3.10).

### 3.7 ROM

128 KiB, read only by `readBootByte`: after a reset the i860 fetches its instructions a byte
at a time (CS8, i860 manual page 3-7) from B ≥ $FFF00000, byte B AND $1FFFF; other addresses
give 0. The ROM runs so until it has copied what it needs and turns CS8 off; after that
nothing reads the ROM, neither as data nor from the host, and nothing writes it [measured,
6.2]. Data accesses to $FFF00000–$FFFFFFFF therefore read 0 and are ignored like any
unmapped address, but for the slot chip's bytes (3.8).

The earlier code answered data reads there with a ROM byte every four addresses and took the
28F010's commands (identify, program, erase). NeXT's tools can rewrite the ROM
(`ND_ROM_Program` and `ND_ROM_Erase` are in NeXT's library); no guest was seen to. **Not
modelled**: a tool that tries finds a ROM that does not answer.

### 3.8 The slot's interface chip (host access at $FsFFFFE8–$FsFFFFFF) [NBIC]

NeXT's specification puts three registers of a board's NBIC in the last bytes of its slot
space: the read-only Interrupt register at $FsFFFFE8, the Interrupt Mask register at
$FsFFFFEC, and the ID register with each of its bytes "mapped to byte 0 of a separate 32-bit
word" at $FsFFFFF0, F4, F8 and FC, most significant first. The Interrupt register "holds the
status of one bit", the board's interrupt signal; bit 7 of the byte carries it and the mask
(the specification's figure: GAD7; NeXT's driver example: `#define SLOT_INTR_BIT 0x80`). The
prose of the *Writing Loadable Kernel Servers* chapter names the two addresses the other way
round; its own example (`mask_reg = intr_reg + 4; *mask_reg = 0; /* Mask it off. */`), the
chip's specification and the driver's traffic (6.2) agree on $E8 for the interrupt and $EC
for the mask, a 1 there letting the interrupt through.

With r = address AND $1F:
- nbicRead: $08 → $80 if control register 1 bit 0 is set, else 0; $0C → $80 if the mask is
  set, else 0; $10, $14, $18, $1C → the bytes of nbicID, most significant first; any other
  r → 0 (the other three bytes of each long word).
- nbicWrite (activity += 1 always): $0C → mask := value bit 7; anything else is ignored
  [assumed: the specification calls the Interrupt register read only and says the ID register
  "can only be read over the NextBus"; what a write does it does not say].
- nbicID = $C0000001: the VALID bit, manufacturer $4000, board 1. [driver: it takes a slot
  for a NeXTdimension when the four bytes read exactly this.]
- ndIRQ = control register 1 bit 0 and the mask: "When the Interrupt Mask register value is 1
  and the NBIC drives the … signal, it generates a corresponding GINT* on the NextBus".

### 3.9 Activity counter **[compat]**

MacXT's own, for the idle skipping of 3.13. Incremented (wrapping) on every write the board
takes at a board address (also ignored ones) and on slot chip writes; on reads of the 512
bytes, of the RAMDAC and of the unmapped addresses below $FF800000; and by a change of
control register 0 through `displayBlank` if the register has been read since the last such
change. Not on reads of main or video memory or of the control registers.

### 3.10 Picture (rgba)

Output width × height × 4 bytes. For each row y: if enabled, copy width × 4 bytes from video
memory at y × rowPixels(screen) × 4 (VRAM pixels are R, G, B, X); otherwise zeros. Then every
alpha byte := 255. (Standard: of 1152 pixels per row the first 1120 are shown.)

Performance (allowed, not required; the implementation does both): the alpha pass may OR each pixel, as a 32-bit word, with
the word whose fourth byte is $FF, which vectorizes; the four bank masks may be inline
values rather than an array, being read on every main-memory access.

### 3.11 Screen-size patches **[compat]**

**describeScreenToKernel()** (kernel already loaded in main memory): extent := vramBytes >> 16,
row := rowPixels; fail (false) if extent > $FFFF or row × 4 > $FFFF. Scan the first 2^18
big-endian longs of main memory (1 MiB), considering only words whose top 6 bits are $39 (or
with immediate) or $3B (orh). Five target words and replacements:
- $EC150040 → $EC150000 | extent; $EC130040 → $EC130000 | extent (`orh 0x40` video extent);
- $E4151200 → $E4150000 | row × 4 (bytes per row);
- $E41C0480 → $E41C0000 | row; $E4100480 → $E4100000 | row (pointer row pixels).
Each must occur exactly once; otherwise change nothing and return false. Else replace all five
and return true.

**describingScreen(screen, inDriver data)**: if width or height ≥ $8000, do nothing. Find every
occurrence of the 10 bytes 48 78 03 40 48 78 04 60 42 A7 (PEA 832; PEA 1120; CLR.L −(SP));
for each one immediately followed by 2F 02 2F 0A (NeXTSTEP 3.3) or 32 42 2F 09 2F 0A
(OPENSTEP 4.2), set bytes +2/+3 := height (big-endian) and +6/+7 := width. Others are skipped.

### 3.12 Dimension.advance(nanoseconds) — timing

State: clock (ns, 0), owed (thousandths of an instruction), blank due (ns), in blank (false).
The display shows 68 pictures a second: frame period ⌊10^9 / 68⌋ = 14,705,882 ns. NeXT's
documentation gives 68 hertz as the vertical blank rate of its displays (6.6). The last
1,000,000 ns of each period are the vertical blanking **[assumed]**: the guests accept
anything from 1% to 95% of the period (6.6). Blank due starts at period − blanking.

Loop while remaining > 0 (negative input = 0):
1. slice := min(remaining, blank due − clock); clock += slice; remaining −= slice.
2. owed += slice × instructionsPerMicrosecond; run ⌊owed / 1000⌋ instructions (3.13); owed :=
   owed mod 1000; total += executed.
3. If clock = blank due: settle (3.13); in blank := not in blank; displayBlank(in blank) (3.4); blank due +=
   the blanking if now in blank, else period − blanking.
Return the instructions executed (idle ones excluded).

### 3.13 Dimension.run(instructions) — execution and wait loops

**The rule.** An i860 that waits goes round a loop which leaves processor and board as they
were. While nothing the i860 could notice happens, any number of whole laps may be left out.
A board that leaves them out must be, whenever it is looked at, exactly where a board that
runs every instruction is.

State: due (instructions the i860 is behind; below 0 when its last pair or trace went past the
mark, which is carried on); the wait loop, if it is in one (instructions in a lap, and the
activity counter and INT pin it was found with); hostWrote; the watch (span 256, instructions
left of it, activity at its start).

`run(count)`:
1. In a wait loop with hostWrote: idleInstructions += count; wake; if resetRequested, clear it
   and reset the processor (as in step 4); return 0. **[compat]** (The write ended the host's
   batch, so the time now owed lies before it.)
2. In a wait loop with activity and INT as found and no reset requested: due += count; leave
   out the whole laps; return 0. Otherwise, if in a wait loop: wake.
3. due += count. If the kernel-screen flag is set and dirbase bit 7 (CS8) is clear: clear the
   flag; kernelRefusesScreen := not describeScreenToKernel().
4. Loop: if resetRequested: clear it, cpu.reset(), set the kernel-screen flag again if screen ≠
   standard. If the CPU is stopped: due := 0, end. If due ≤ 0 or a wait loop was found, end.
   Run the smaller of due and what is left of the watch (it returns early on needsAttention),
   and take what was executed from both. When the watch is over and at least 128 are due:
   if activity changed during it, double the span (up to 16,384); else look for a loop. Begin
   the next watch.
5. Leave out the whole laps still due. Return the instructions executed in step 4.

Leaving out laps: passed := ⌊due / lap⌋ × lap; due −= passed; idleInstructions += passed.

Looking for a loop: snapshot the CPU; up to 64 single cycles, taken from due (hence the 128: a
cycle is at most an aligned pair, and the look may not run ahead of time); if activity changes
or the CPU stops, give up; if the CPU state equals the snapshot, that is a lap. Not found:
double the span.

Settling (in a wait loop with due > 0): run what is due, less than a lap. The i860 stays in the
loop, wherever on it it now is. Done before each start and end of the blanking (3.12 step 3) and
by `hostWillWrite()`, which then sets hostWrote; so the i860 meets every change at the place it
had reached. Those instructions are not in any return value.

Waking: no wait loop, hostWrote false, the watch begins again with span 256.

### 3.14 The board in its host's address space [NBIC]

"Each board is allocated 256 Mbytes of board address space at sXXXXXXXh" and "16 Mbytes of
address space within the slot space at address FsXXXXXXh, where s is the slot ID of the
board" (NeXT's specification, chapter 1). NeXT's driver maps the board's registers at
$sF800000, shared memory at $s83F0000 and the chip's registers at $FsFFFFE0 [driver], and
NeXT's ROM reports a failed address of the board as the host's ("VRAM test 1 failed at
0x2e800000", 6.2).

The board sits in slot 2. Two ranges of the host's 32-bit addresses reach it:
- board space: every address whose top four bits are 2 ($20000000–$2FFFFFFF);
- slot space: every address whose top eight bits are $F2 ($F2000000–$F2FFFFFF).

`address(forHost: A)`: board space → A OR $F0000000; slot space → A OR $0F000000; any other A
→ nil. Both results are board addresses as in 3.2 (the two ranges overlap on the board's last
16 MiB: host $2Fxxxxxx and $F2xxxxxx are the same cells).

`isRegister(B)`: B ≥ $FF000000 — the 512 bytes, the RAMDAC, the control registers and
the slot's chip, everything but main and video memory. After an access to one the host must
stop the batch of instructions it is running, so that the i860 runs before the host's next
instruction can depend on it (MacXT policy; the machine does it, section 3.2 of
`Packages/MacXTMachine/CLEANROOM_SPEC.md`).

`isSlotChip(B)`: B ≥ $FFFFFFE8 — the last 24 bytes, the registers of the slot's NBIC (3.8).
They are a byte wide to the host: the host reads and writes them a byte at a time, also when
its own access is a word or a long (most significant byte first, at ascending addresses).

`hostByte(at: B)`: slot chip → `nbicRead(B)`; else `readByte(at: B)`. `setHostByte(v, at:
B)`: slot chip → `nbicWrite(v, B)`; else `writeByte(v, at: B)`. Words and longs outside the
slot chip go to `readWord`/`longRead`/`writeWord`/`writeLong` (3.3). Every access answers:
the board gives the host no bus error.

The interrupt: the slot's line to the host is `ndIRQ` (3.8). The host copies it to its
remote-interrupt request after every catch-up (3.15); there is no path the other way.

### 3.15 Pace: the i860 in step with the host **[compat]**

Emulator policy throughout; the only hardware fact is that the i860 has its own clock (50
MHz here, one instruction a cycle: `instructionsPerMicrosecond`, 3.12).

The host counts instructions; each is `cyclesPerInstruction` cycles of a clock of `clockMHz`
megahertz. The machine passes the two numbers its own device time is counted with: 4
cycles an instruction, and the clock of its board (50 MHz, 66 on a turbo board; 25 while a
board that is not a turbo runs its boot ROM). The examples below use other numbers.

State of a `DimensionPace`: syncedAt (0), carry (0), passed over (0).

`catchUp(board, to: n, cyclesPerInstruction: c, clockMHz: f)`:
1. behind := n − syncedAt. If behind ≤ 0, return nil and change nothing.
2. scaled := behind × c × 1000 + carry; carry := scaled mod f.
3. work := board.advance(nanoseconds: ⌊scaled / f⌋) (3.12).
4. If board.kernelRefusesScreen (3.13 step 2), throw `DimensionUnfit.screenRefused`; syncedAt
   and the passed-over count stay as they were (the carry has moved).
5. syncedAt := n. rest := passed over if work = 0, else 0. passed over := 0. Return rest.

rest is the number of host instructions that were skipped as an idle loop while the board
executed nothing either: the host may count them as time in which nothing in the machine
worked. If the board worked, the host's idle time was not rest.

After a catch-up that returned a number, the host notes `board.idle` (3.13) and copies `ndIRQ`
(3.14). While the board is idle, the host's first write to it must end the host's batch, so
that the board wakes at that instruction and not at the end of a long batch (the machine
does this; see 3.2 of the machine's specification).

When the host catches up:
- before any batch, if `isDue` (32 or more instructions since the last catch-up);
- after its run ends;
- before every instruction in the stepwise reference loop.

`batchCap(board, idle, c, f)`: busyBatch (512) if the board is nil or not idle; else
max(512, ⌊board.nanosecondsToRetrace × f / (c × 1000)⌋) — an idle board cannot change before
its next retrace, so the host may run to it in one batch.

### 3.16 What the board cannot be fitted to

`Dimension.fitted(rom:screen:hasSlots:)`: `hasSlots` false → throw `DimensionUnfit.noSlot`;
else `Dimension(rom: rom, screen: screen)` (slot 2, banks for the screen). Of NeXT's machines
only the NeXTcube and NeXTcube Turbo have NextBus slots (their `BoardFacts`,
`../MacXTBoard/NeXTcube/CLEANROOM_SPEC.md`); the NeXTstations have none.

`DimensionUnfit.screenRefused`: thrown by `catchUp` when a screen other than NeXT's was asked
for and the kernel the host loaded into the board is not one in which the five instructions
of 3.11 are found once each. The board is left as it is; the machine must stop, since the
kernel would draw to a screen of another size than the one shown. **[compat]**

The machine turns `noSlot` into its `needsCube` and `screenRefused` into its
`dimensionScreenUnsupported` (their texts are the machine's).

### 3.17 Byte lanes between the i860 and the board **[compat]**

In no Intel manual and no NeXT document the project holds: the board's wiring, known from
what the board's ROM and NeXT's i860 kernel need in order to run. The `I860` package's
sources mark their use of it "Not from the manual" and refer here (and to `CLEANROOM_II.md`
4.13, which has the same table).

The board's memory is bytes in the host's order (`longRead(at: B)` = the long whose most
significant byte is byte B). The i860's eight data lanes are joined to it reversed within
each aligned eight bytes: the processor's byte P is the board's byte P XOR 7. So, for the
processor's physical address P:

| Access | Board access |
|---|---|
| 8, 16, 32 bits of data with BE clear | byte at P XOR 7, word at P XOR 6, long at P XOR 4 |
| the same with BE set | at P (the manual's complement of the low three bits, page 3-5, undone by the wiring) |
| 64-bit operand | low word = long at P + 4, high word = long at P; BE not consulted |
| 128-bit operand (`fld.q`, `fst.q`; `pfld.q` on the N11) | word k = long at P + 4 × (k XOR 1) |
| `pst.d` with a partial pixel mask | operand byte i = byte at P + 7 − i |
| instruction pair at P outside CS8 | instruction at P = long at P + 4; at P + 4 = long at P; BE not consulted |
| page directory / page table entry at E | long at E XOR 4, read and (A bit) written back; BE not consulted |
| N11 I/O port operand | as data of its width |
| instruction pair in CS8 | `readBootByte(at: P + k)`, k = 0…7, byte k = bits 8k…8k + 7: flash cell (address AND $1FFFF), no reversal |

Words and longs keep the board's byte order; only the address changes. A host that wants a
little-endian i860 to find the long V at X writes V big-endian at X XOR 4, as NeXT's kernel
loader does (hence 3.11's search of main memory as big-endian longs).

---

## Part 4 — Test files

| Test | Behaviour pinned |
|---|---|
| `dimensionMemoryMap` | The board at $Fxxxxxxx and at its slot's $2xxxxxxx, not elsewhere; banks 16 MiB apart; long at bank end; empty bank reads 0; video memory repeats (written at $FE800000, read at $FE000000); vramWrites; the 512 bytes; unmapped blocks read 0. |
| `dimensionROMIsFetchedByteWideAndNotOtherwise` | Boot bytes through the last megabyte; data reads there give 0 and writes change nothing; a short image is zero-filled. |
| `dimensionControlRegisters` | Registers 0 and 1 start at 0; $30 = $10 OR slot, read only; a byte or word read has the bytes of the long it addresses and word writes are ignored; INT pin for the two pairs and not for $020/$010 or $400/$200; reset bit, also as the driver writes it; register 1 → slot interrupt, masked; the register at $2000 and `displayEnabled`; $1000, $3000, $0020, $10D0 read 0; `resetRegisters`. |
| `dimensionBlankingSetsItsLevelAndItsInterrupt` | displayBlank sets $180 and clears $100; with the kernel's enables the interrupt, cleared by writing the bit 0; activity only for a change that was looked for. |
| `dimensionDataPathTakesWhatItIsSentAndRAMDACAnswers` | The ROM's data-path writes read back 0 and $360 is never busy; Bt463 ID $2A and revision $0A at the four byte addresses, nothing at the others. |
| `dimensionSlotChipRegisters` | ID bytes; Interrupt and Mask as bit 7 of the first byte of their long words; the mask as the driver writes it; read-only registers unchanged by writes. |
| `boardKeepsTimeWithTheHost` | 33 instructions/µs; the blanking from 13,705,882 ns to 14,705,882 ns of each period; an idle branch loop is skipped until the INT pin changes, then the interrupt is taken. |
| `boardPicture` | 1152-pixel rows, first 1120 shown, alpha forced 255; blanked picture black. |
| `screenSizingAndResetBoundary` | hd: 16 MiB video, 1920-pixel rows; reset keeps memory and clears control register 0; zero advance; first blanking 13,705,882 ns on. |

`DitherTests.swift` and `LaneTests.swift`:

| Test | Behaviour pinned |
|---|---|
| `ditherTransfersMatchByteModel` | Every offset 0–515 from $FF000000 written and read at each width against a 512-byte model: whole accesses inside the 512 bytes are their big-endian bytes, others read 0; activity counts every access; no video writes. |
| `ditherSnapshotKeepsIndependentBytes` | A copied board's 512 bytes are its own. |
| `ditherTransferBenchmark` | Opt-in (`MACXT_ND_BENCHMARK=1`): timing of dither memory traffic. |
| `dataLanesAreReversedWithinEightBytes` | 3.17 with the real processor in CS8: byte, word and long loads and stores with BE clear, a 64-bit load and store. |
| `instructionsLieInTheOtherHalfOfTheirEightBytes` | 3.17: code stored by the host at address XOR 4 runs once the ROM has left CS8. |
| `pageTableEntriesLieInTheOtherHalfToo` | 3.17: a two-level translation through entries stored at address XOR 4; the A bit written back there. |

`WaitLoopTests.swift` (section 3.13):

| Test | Behaviour pinned |
|---|---|
| `aSleepingBoardIsWhereAWakingOneIs` | Six loops (1 to 43 words, one that polls the blanking, one that never repeats) with blanking interrupts, 250 random stretches each and host writes and resets between them: processor state, registers, interrupt count and instructions passed equal those of a board that runs everything (`sleepsInWaitLoops` false); the loops that can be slept through are. |
| `aHostWriteWakesTheBoardAfterTheTimeBeforeIt` | After `hostWillWrite` and a write, the next stretch is slept through and the one after sees the write. |
| `aHostResetIsNotSleptThrough` | A reset so written is taken by the end of that next stretch. |

`SlotTests.swift` (sections 3.14–3.16):

| Test | Behaviour pinned |
|---|---|
| `hostAddressesOfTheBoard` | $20000000 → $F0000000, $28001000 → $F8001000, $2FFFFFFF → $FFFFFFFF, $F2000000 → $FF000000, $F2FFFFE8 → $FFFFFFE8; nil for 0, $02000000, $1FFFFFFF, $30000000, $48000000, $F0FFFFE8, $F1FFFFFF, $F3000000, $F4FFFFF0; register and slot-chip boundaries at $FF000000 and $FFFFFFE8. |
| `hostBytesGoToTheBoardOrToItsSlotChip` | A byte stored in main memory through `setHostByte`; 0 below the chip; ID bytes $C0 … $01; mask written and read; writes to the Interrupt and ID registers change nothing; `ndIRQ` and Interrupt $80 after control register 1 bit 0 with the mask set, not with it clear. |
| `boardNeedsAMachineWithSlots` | `noSlot` without slots; with them, a board with the screen asked for (default standard). |
| `paceTurnsHostInstructionsIntoBoardTime` | `isDue` at 32; nil when nothing is owed; 100 instructions × 3 cycles at 25 MHz = 12,000 ns (to the blanking 13,693,882); the carry: eleven single instructions at 33 MHz are 1,000 ns; a host count below syncedAt changes nothing. |
| `instructionsPassedOverAreRestOnlyWhileTheBoardRestsToo` | Passed-over instructions return 0 while the board works; once it idles they are returned, summed, once. |
| `batchIsShortWhileTheBoardWorksAndRunsToTheRetraceWhileItIdles` | 512 for no board and for a working board; 114,215 for an idle board 13,705,882 ns from its blanking at 25 MHz; 512 again 10,000 ns from it. |
| `paceStopsAtAKernelThatCannotBeGivenTheScreen` | hd board leaving CS8 with no kernel: `screenRefused`, syncedAt not advanced by the refused call; the standard screen is never refused. |
| `driverPatchReachesBytesReadStraightIntoMemory` | The raw-bytes form of `describingScreen` gives the same bytes as the `Data` form and leaves other bytes alone. |

Benchmark tests:

| Test | Behaviour pinned |
|---|---|
| `dimensionMemoryTrafficIsStable` | Long, word and byte writes and reads over every main-memory bank (all fitted, and banks [16, 0, 16, 16]) and video memory give fixed checksums, including vramWrites and activity. |
| `dimensionBenchmark` | Opt-in (`MACXT_ND_BENCHMARK=1`): 2,000 rounds of that traffic and 50 1920 × 1080 pictures. Reference (release): memory 14.96 → 14.78 ms, pictures 22.4 → 13.3 ms, same checksums. |

## Part 5 — Not modelled
Video input/output chips and the IIC bus (3.6), JPEG compression, video DMA, rewriting the ROM
(3.7), the "video" blanking and the other bits of control register 0 (3.4), memory banks of
4 MiB, the i860's reach beyond its own board (3.2), the host's NextBus side beyond the slot
chip's registers and the address decode of 3.14 (no bus arbitration, no other slot),
cache/timing effects of bus cycles.

---

## Part 6 — The board: evidence

Measured on MacXT in December 2026 by logging every access to the board at or above
$FF000000, from the i860 and from the host apart, the megabytes of memory each side touched,
the ROM bytes fetched, and the driver's lines in the system log; and by running with one rule
changed and comparing both screens. Board ROM version 43; host ROM Rev 2.5 v66 (NeXTcube) and
Rev 3.3 v74 (NeXTcube Turbo); NeXTSTEP 3.3 and OPENSTEP 4.2.

### 6.1 The runs

- The board with no system on the disk (300 million host instructions): the i860 runs its ROM
  and waits; the host's ROM reads the ID register and nothing else.
- NeXTSTEP 3.3 and OPENSTEP 4.2 from the hard disk on the two cubes, 1500 million
  instructions: the driver finds the board, loads NeXT's i860 kernel through the ROM, and the
  Window Server draws the Workspace on the board's screen.
- NeXTSTEP on the NeXTcube further: the mouse moved and clicked on the board's screen; the
  user logged out (the Window Server starts again); `reboot` typed at the kernel's monitor
  (the system shuts down and starts again through the host's ROM).
- The driver's report in the system log each time: "NeXTdimension Board in Slot 2: ROM
  Version 43, Memory Controller step 1, i860 step C.1; 32 Mbytes of DRAM installed, NTSC
  video configured", then "NeXTdimension server running".

### 6.2 What is accessed

| Where | Who | What |
|---|---|---|
| ROM, boot bytes at $FFFxxxxx | i860 | fetched byte-wide from reset; no data read of the ROM by either side in any run, and no write |
| $FF000000–$FF0001FF | i860 (ROM) | longs: its return addresses and variables ($FF0001E8, $FFFE072C … are read back) |
| $FF000300–$FF00033C | i860 | sixteen longs written 4, never read |
| $FF000340 / 344 / 348 | i860 | written $91, $9D, $92 / $FF / $0A; $340 read three times |
| $FF000360 | i860 | written 7 times ($A000E000 …), read about 6000 times |
| $FF000364 | i860 | written 542 times ($A00000xx) |
| $FF200000, 4, 8, C | i860 and host | bytes: the RAMDAC, written; register $FF200008 read once |
| $FF400000 | i860 | read 5 or 6 times, a long |
| $FF800000 | both | longs: 3.4 |
| $FF800010 | both | longs: i860 writes 1, host writes 0; both read |
| $FF800030 | i860 | read: $12 |
| $FF801000 | i860 | written 0 three times, read once |
| $FF802000 | both | host writes 1; i860 writes 0 and 1, reads once |
| $FF803000 | i860 | written 1 once |
| $FFFFFFE8–EB, EC–EF, F0–FC | host | bytes: Interrupt read, Mask written ($80 00 00 00; 0 at shutdown), ID read |
| $FFFFFFE0 | host | one long read twice |
| main memory | i860 | all of banks 0 and 1; the first megabyte of banks 2 and 3 (empty) |
| main memory | host | writes the first megabytes of bank 0 (the kernel) and $F83Fxxxx; reads there and the last megabyte of banks 1, 2 and 3 |
| video memory | i860 | $FE000000–$FE3FFFFF and $FE800000–$FEBFFFFF |
| $28000004 | i860 (ROM) | read, early in its start: the only address used that is not at $Fxxxxxxx |

No other register address at or above $FF000000 appears in any run.

With video memory answering only at $FE000000–$FE3FFFFF the driver logs: "Power-on Self Test
Failure: VRAM test 1 failed at 0x2e800000; bad bits 0xaaaaaa0a" and the board is not used.

### 6.3 NeXT's driver, from its code

- It looks at each slot's ID register through $F0FFFFE0 + (slot / 2) × $2000000 and takes the
  board when the four bytes are $C0000001.
- It maps $4000 bytes at (slot / 2) << 29 OR $0F800000 (the control registers), $20 bytes at
  the chip's registers, and $10000 bytes at … OR $083F0000.
- To reset: if (control register 0 AND 6) ≠ 6 it writes 1 to the register and reads it up to
  1000 times, with a wait of 100 between, until (… AND 6) = 6; failing that: "NeXTdimension Board in Slot %d
  failed to reset."
- Its report names what the ROM tells it: ROM version, memory controller step, i860 step,
  megabytes of DRAM, PAL or NTSC, "JPEG hardware installed", "monitor disconnected", and the
  ROM's test failures ("VRAM test", "DRAM test … in bank", "IIC bus programming test").

Seen: at `reboot` the driver clears the slot's interrupt mask and writes 1 to control
register 0; the ROM then runs again (its writes of $1002, 2 … to the register come a second time), and after the restart the driver finds bits 1 and 2 set and does not reset.

### 6.4 Control register 0 in use

- The ROM writes $1002, 2, $1002, 2, $1482, $482, $1482, $482, $8482, $9482, $9486: it sets
  bits 1, 2, 7 … itself.
  While it waits it reads the register tens of thousands of times as bits $100 and $080
  change.
- For every message the host reads the register, writes it back with $008 set
  ($9054 → $905C), and the i860 writes it without ($9054). With that interrupt left out the
  kernel is never loaded.
- The kernel writes $040 and $010 set ($9054). After each blanking it writes the register
  with $080 clear; with the interrupt of that pair left out it does so far less often
  (112,000 logged accesses against 152,000) and the pictures are the same.
- The earlier code's other two pairs ($020 with $010, $400 with $200) left out: the same
  traffic to the last access. Its video blanking ($400, $800) left out: the same pictures;
  the kernel had cleared $400 5435 times while it was there.
- Bit $100 never set (only $080 at each blanking): the driver logs "monitor disconnected"
  and "Power-on Self Test Failure", and the board is not used. No blanking at all: the same.

### 6.5 Tried without

NeXTSTEP 3.3 on the NeXTcube, 1500 million instructions; both screens compared with the
earlier code's.

| Rule of the earlier code | Changed to | Result |
|---|---|---|
| $FF000360 reads busy for ten reads after a write | never busy | same pictures |
| $FF000340–$FF00035C keep their values; four start at $C, $C, $D, $D | read 0 | same pictures, same traffic |
| the ROM takes the 28F010's commands | writes ignored | same traffic: nothing writes it |
| control register 0 starts at 2 | 0 | same traffic |
| the register at $30 reads $12 | $02 / $32 | the driver reports step 0 / step 3; the board is used; at step 0 the board's picture differs in 6% of its pixels at that instant |
| ID register $C0000001 | $C0000002 | no board found |
| blanking half of every 1/68 s; first change after 1 ms | 1%, 5%, 50%, 95% of 1/68 s; 60 a second; first change elsewhere | same pictures |

All of the changes of the middle column together (blanking 6.8% of 1/68 s): the same pictures
on the two cubes with both systems, and with no system.

### 6.6 The blanking

NeXT's documentation gives the rate: "If the vertical blank rate is 68 hertz, it is useless
to pump out more than 68 animation frames every second" (README of the BackSpace example,
NeXTSTEP 3.3 Developer). How long the blanking lasts no source held says; 1 ms of the 14.7 ms
is assumed, and 6.5 shows the guests do not tell.

Looked for again on 24 December 2026. No timing of NeXT's for the board's video was found. Two
figures from outside agree with about 1 ms and are no more than an indication: BYTE's article on
the first machine (November 1988) gives the MegaPixel Display "a vertical refresh rate of 68.3
Hz", and a forum post (68kmla.org) gives NeXT's 21-inch color display, N4005, a horizontal rate
of 61 kHz and a vertical one of 68 Hz, without saying where from. 61,000 lines a second at 68
pictures are 897 lines a picture, 65 more than the 832 shown: 1.07 ms. Of this document's other
three marks, a write to the slot chip's read-only registers was looked for in the chip's
specification again: it says what 3.8 quotes and no more. For the host's reset reaching the
board and for the other slots nothing was found.

MacXT2's board (`NeXTdimensionBoard.swift`, `NeXTMotherboard+NextBus.swift`), read the same day
for the four marks. It gives no source for any of them, and says of the blanking itself that
its length is assumed. Two it has as here: the machine's reset resets the board, and of the
slot chip's registers only the mask takes a write. Two it has otherwise. Its blanking is a
twentieth of the period, 0.735 ms, at the period's start. And an address of the i860's in
another slot goes to the CPU board's own bus, so that the i860 could read the 68040's memory at
slot 0, a bus error there reading 0. That is how the NextBus is laid out [NBIC, "Addressing the
NBIC": each slot has "256 Mbytes of board address space at sXXXXXXXh"], but no guest was seen to use an address outside the board's own
slot (6.2), so nothing here depends on it and the other slots stay empty.

### 6.7 The earlier code and this one

The same runs with both (6.1; and the 1920 × 1080 screen with NeXTSTEP on the NeXTcube): both
screens the same pixel for pixel at 1500 million instructions, but for OPENSTEP 4.2 on the
NeXTcube Turbo, whose board picture is still being drawn then and is the same at 2000 and
2500 million. After the mouse click, the logout and the `reboot` the screens are the same.

### 6.8 The memory controller step: sources

No manual held, and none found on the internet, describes the register at $FF800030. What
exists is what real boards print. NeXTSTEP's driver reports bits 7–4 as "Memory Controller
step" and bits 3–0 are the slot, so a board in slot 2 that reports step 1 reads $12.

| Source | What it shows |
|---|---|
| NeXT Computers forum, "Problem after NeXTStep 3.3 Installation", https://www.nextcomputers.org/forums/index.php?topic=1715.0 | the system log of a NeXTcube with a real NeXTdimension in slot 2: "ROM Version 43, Memory Controller step 1, i860 step C.1" |
| comp.sys.next.hardware, 2 September 1997, "Re: ND & callout_dispatch() ?", https://ftp.nice.ch/peanuts/GeneralData/Usenet/news/1997/_Hard-09.html | an owner of a real board: "Memory controller step 1, i860 step C.1" |

Both name step 1 and no other step was found. $12 is therefore a hardware fact, not an
emulator choice; 6.5 shows steps 0 and 3 only make the driver print a revision real boards
were not seen to print (and at step 0 the board's picture differed in 6% of its pixels at
that instant).
