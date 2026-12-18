# NeXTdimension — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTDimension/NeXTdimension/` (library product `NeXTdimension`): the
NeXTdimension NextBus board — its address map, main and video memory, memory controller, data
path, Bt463 RAMDAC wiring, Intel 28F010 flash EEPROM, NBIC slot registers, picture
extraction, screen-size support, and the `Dimension` wrapper that runs the board's i860 in step
with machine time, including idle-loop skipping.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: derived by reading every source and test file of the package (MacXT HEAD
5ea962c). The i860 core is the external `I860` package (`../../../I860`, specified in its own
`Documentation/Clean-room-specification.md`); the RAMDAC is `Bt463RAMDAC` (its own
`CLEANROOM_SPEC.md`). No NeXT manual for the NeXTdimension is held: what is modelled is what
the board ROM and NeXTSTEP's NDserver exercise, with the i860 and the 28F010 per their
manufacturers' manuals. The video I/O chips on the IIC bus, the JPEG path and video DMA are not
modelled (registers store values). Policy choices are marked **[compat]**.

Notation: all multi-byte memory is big-endian. "Board address" = an address with its top four
bits forced to 1 (A | $F0000000): the i860's addresses, the host's board space ($2xxxxxxx for
slot 2) and the host's slot space ($F2xxxxxx, last 16 MiB) all select within $F0000000–
$FFFFFFFF.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTdimension` and test target `NeXTdimensionTests` of `Packages/MacXTDimension/Package.swift` (tools 6.0, macOS 14+). Depends on `I860` (package `I860`), `Bt463RAMDAC` (package `MacXTChips`), `GuestScreen` (package `MacXTHost`). |
| `LICENSE`, `NOTICE.md`, `EXTRACTION.json`, `PROVENANCE.json` | — | MIT licence; legacy-extraction notice (not clean-room); hashes. |
| `Sources/NeXTdimension/Dimension.swift` | 402 | `DimensionBoard` (conforms to `I860Bus`): state, address decode, fast and slow access paths, memory controller, data path, flash, NBIC, picture entry point. |
| `Sources/NeXTdimension/DimensionExecution.swift` | 168 | `Dimension` class: board + `I860`, machine-time advance, retrace timing, reset, idle-loop detection, kernel screen patch trigger. |
| `Sources/NeXTdimension/DimensionStorage.swift` | 62 | Internal `DimensionStorage`: zeroed 64 MiB main memory and video memory blocks, shared by board copies; RGBA conversion. |
| `Sources/NeXTdimension/DimensionScreen.swift` | 65 | `DimensionBoard` extension: row pixels, video memory size, bank sizes, kernel patch, Window Server driver patch. Was `ScreenSize.swift` (108 lines) until `ScreenSize` itself moved to the `GuestScreen` module of `MacXTHost`. |
| `Sources/.DS_Store` | 0 | Empty Finder metadata; no role. |
| `Tests/NeXTdimensionTests/DimensionTests.swift` | 196 | Swift Testing; see Part 4. |
| `Tests/NeXTdimensionTests/ScreenTests.swift` | 16 | Swift Testing; see Part 4. |
| `Tests/NeXTdimensionTests/DimensionBenchmarkTests.swift` | 53 | Swift Testing: memory traffic checksum, opt-in benchmark; see Part 4. |

From I860: protocol `I860Bus` — byte/word/long read and write, `readBootByte(at:)`,
`interruptRequest` (INT pin), `needsAttention` (makes `I860.run` return after the cycle that
set it). Class/struct `I860` members used: `init()`, `reset()`, `run(memory:instructions:)
-> Int` (executed count), `cycle(memory:)`, `isHalted`, `executed: UInt64`,
`hasSameState(as:)`, control-register subscript (`[.dirbase]`, `[.epsr]`); it is a value
type (copied to snapshot state). From Bt463RAMDAC: `Bt463()`, `readByte(_ register: UInt32)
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
| `static let defaultBanks = [16, 16, 0, 0]` | MiB per bank. |
| `static let videoRowPixels = 1152` | |
| `static func rowPixels(_ screen:) -> Int` | 1152 for standard, else screen width. |
| `static func videoMemoryBytes(_ screen:) -> Int` | max(4 MiB, smallest power of two ≥ rowPixels × 4 × height + 16). Standard 4 MiB, hd 8 MiB. |
| `static func banks(_ screen:) -> [Int]` | defaultBanks for standard, else [16, 16, 16, 16]. |
| `static let nbicID: UInt32 = 0xC000_0001` | |
| `let screen: ScreenSize`, `let rowPixels: Int`, `let vramBytes: Int` | |
| `init(rom: Data, slot: Int = 2, banks: [Int] = defaultBanks, screen: ScreenSize = .standard)` | 3.1. |
| `var ram: [UInt8]` / `var vram: [UInt8]` | Copies (64 MiB / vramBytes). |
| `func withVideoMemory(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R` | Direct read-only view. |
| `func withMainMemory(_ body: (UnsafeMutableRawBufferPointer) throws -> R) rethrows -> R` | Direct mutable view. |
| `private(set) var vramWrites: Int` | Count of writes to video memory (wrapping). |
| `private(set) var activity: Int` | Wrapping counter of every write and every device read (3.9). |
| `private(set) var csr0: UInt32` | |
| `private(set) var vramControl: UInt32` | |
| `var resetRequested: Bool`; `var needsAttention: Bool` (= resetRequested) | |
| `var interruptRequest: Bool` | 3.4. |
| `var hostInterruptPending: Bool` | NBIC status AND mask AND $80 ≠ 0. |
| `var displayEnabled: Bool` | vramControl bit 0. |
| `mutating func resetRegisters()` | 3.1. |
| `mutating func displayBlank(_ blank: Bool)`, `videoBlank(_:)` | 3.4. |
| `readByte/readWord/longRead(at:)`, `writeByte/writeWord/writeLong(_:at:)` (all mutating) | 3.2–3.3. |
| `mutating func readBootByte(at:) -> UInt8` | ROM region → rom[address AND $1FFFF]; else 0. |
| `func nbicRead(_ register: UInt32) -> UInt8?`; `mutating func nbicWrite(_ value: UInt8, _ register: UInt32) -> Bool` | 3.8. |
| `static func rgba(vram: [UInt8], enabled: Bool, screen: ScreenSize = .standard) -> [UInt8]` | 3.10. |
| `mutating func describeScreenToKernel() -> Bool` | 3.11. |
| `static func describingScreen(_ screen:, inDriver data: inout Data)` | 3.11. |

### 2.3 `public final class Dimension: @unchecked Sendable`

| Member | Behaviour |
|---|---|
| `var cpu: I860`, `var board: DimensionBoard` | |
| `var instructionsPerMicrosecond = 33` | |
| `init(rom: Data, slot: Int = 2, banks: [Int]? = nil, screen: ScreenSize = .standard)` | Board with banks ?? banks(screen); kernel-screen flag := screen ≠ standard; cpu.reset(). |
| `private(set) var kernelRefusesScreen: Bool` | |
| `@discardableResult func advance(nanoseconds: Int) -> Int` | 3.12. |
| `var nanosecondsToRetrace: Int` | min(display due, video due) − clock. |
| `func reset()` | board.resetRegisters(); cpu.reset(); kernel-screen flag := screen ≠ standard; idle false; quiet calls 0. Memory kept. |
| `private(set) var idleInstructions: Int`, `private(set) var idle: Bool` | |
| `@discardableResult func run(instructions count: Int) -> Int` | 3.13. |

Used from one thread at a time.

---

## Part 3 — Detailed behaviour

### 3.1 Board construction and register reset

- Preconditions: exactly 4 banks, each 0, 4 or 16.
- ROM := first 128 KiB of `rom`, zero-padded to 128 KiB (a private copy; guest flash writes
  stay in it).
- Memory: 64 MiB main memory and vramBytes of video memory, both zero, allocated once and
  shared by copies of the board (allocation failure is fatal).
- Bank mask n = 0 for an empty bank, else $03000000 OR (size MiB × 2^20 − 1).
- slot ID := slot OR $10 (memory controller step 1).
- Data path registers [4], [5], [6], [7] := $C, $C, $D, $D; all others 0. Dither memory 512
  zero bytes. RAMDAC fresh. CSR0 := $002 (CS8). All other registers, flash command, NBIC and
  counters 0.
- resetRegisters(): CSR0 := $002; CSR1, CSR2, the 16 DMA registers, VRAM control, DRAM
  control, NBIC status and mask, flash command := 0; resetRequested := false. Kept: memory,
  ROM contents, slot ID, data path, display offset, IIC state, dither, RAMDAC. **[compat]**

### 3.2 Address map (board address B = A OR $F0000000)

| B range | Region |
|---|---|
| $F8000000–$FBFFFFFF | main memory bank (B >> 24) AND 3; empty bank if its mask is 0; else RAM index = B AND mask (banks 16 MiB apart; a 4 MiB bank repeats within its 16 MiB) |
| $FE000000–$FEFFFFFF | video memory, index = B AND (vramBytes − 1) (repeats) |
| $FFF00000–$FFFFFFFF ((B >> 16) AND $FF ≥ $F0) | flash ROM |
| $FF000000–$FF00FFFF | data path (offset = B AND $FFF) |
| $FF200000–$FF20FFFF | RAMDAC, register = (B >> 2) AND 3 |
| $FF800000–$FF80FFFF | memory controller, offset = B AND $3FFF (long accesses only) |
| everything else (incl. $FF400000 block, $FC, $FD, $F0–$F7) | unmapped: reads 0, writes ignored |

### 3.3 Access rules

Fast paths: main memory for any size; video memory for longs. An access that would run past
the end of its block takes the slow path, where only bytes are served for RAM; a word or long
running over the end of RAM or video memory reads 0 and is not stored.

| Region | Byte read | Word read | Long read | Writes (byte/word/long) |
|---|---|---|---|---|
| main memory | byte | BE word | BE long | stored |
| video memory | byte | BE word (if index + 1 < size) | BE long | stored; vramWrites += 1 |
| empty bank / unmapped | 0 | 0 | 0 | ignored |
| ROM | flash read (3.7) at (B >> 2) AND $1FFFF | that byte << 8 | that byte << 24 | flash write at (B >> 2) AND $1FFFF with the byte / top byte of word / top byte of long |
| data path, offset < 512 (byte), < 511 (word), < 509 (long) | dither bytes | BE from dither | BE from dither | stored into dither |
| data path, other offsets | low 8 bits of register read (3.6) | low 16 bits | register read | register write with the value zero-extended |
| RAMDAC | readByte(reg) | byte << 8 | byte << 24 | writeByte(byte / top byte of word / top byte of long, reg) |
| controller | 0 | 0 | 3.5 | byte/word ignored; long → 3.5 |

The ROM is a byte every four addresses on the top byte lane; 128 KiB repeating through the
megabyte (repeat every 512 KiB of address).

### 3.4 CSR0, interrupts, retrace

CSR0 bits: $001 reset, $002 CS8, flags $008/$020/$080/$400 each with its mask bit directly
below ($004/$010/$040/$200); $080 display-retrace interrupt, $100 display blanking, $400
video-retrace interrupt, $800 video blanking.
- interruptRequest (i860 INT pin) = CSR0 AND (CSR0 << 1) AND $4A8 ≠ 0.
- displayBlank(true): CSR0 |= $080 | $100; false: clear $100. videoBlank(true): |= $400 |
  $800; false: clear $800. (Interrupt flags stay until the i860 writes CSR0.)

### 3.5 Memory controller (long accesses, offset = B AND $3FFF)

| Offset | Read | Write |
|---|---|---|
| $0000 | CSR0 | CSR0 := value; if bit 0: resetRequested := true and bit 0 cleared |
| $0010 | CSR1 | CSR1 := value; NBIC status bit 7 := value bit 0 (board → host interrupt) |
| $0020 | CSR2 | store |
| $0030 | slot ID | store |
| $1000–$10F0, multiple of $10 | DMA register n = (offset >> 4) AND $F; registers 11 and 13 are one register (stored as 11) | store at that register |
| $2000 | VRAM control | store |
| $3000 | DRAM control | store |
| other | 0 | ignored |

### 3.6 Data path registers (offset = B AND $FFF, ≥ dither range)

| Offset | Read | Write |
|---|---|---|
| $300–$33C, multiple of 4 | display offset (one register) | display offset := value |
| $340, $344, $348, $350, $354, $358, $35C | dataPath[(offset − $340) / 4] | store |
| $360 | IIC status: while busy reads remain, take one and return bit 31 set; otherwise 0 | busy reads := one per bit of an IIC byte frame (start, 8 data, acknowledge) |
| $364 | 0 | same as $360 write |
| other | 0 | ignored |

So after a byte is sent the status shows busy for exactly ten reads. **[compat]**

### 3.7 Flash EEPROM (Intel 28F010 subset)

Command register (initially 0). Read at ROM index i:
- 0 → rom[i]; $90 → $89 if i = 0 else $B4 (manufacturer/device ID); $A0 (erase verify) →
  command 0, return rom[i]; $C0 (program verify) → command 0, return rom[last programmed index];
  any other command → 0.
Write value v at index i:
- command $40 (program): rom[i] := v (stored as is), last := i, command 0.
- command $20 and v = $20 (erase confirmed): every ROM byte := $FF (command stays $20).
- otherwise: command := v.

### 3.8 NBIC slot registers (host access at $FsFFFFE8–$FsFFFFFF)

register r := address AND $1F.
- nbicRead: r 0–7 → nil (bus error); 8 → status; $C → mask; $10, $14, $18, $1C → bytes of
  nbicID, most significant first ($C0, $00, $00, $01); others → 0.
- nbicWrite (activity += 1 always): $C → mask := value, true; $D–$F → ignored, true; anything
  else → false (bus error).

### 3.9 Activity counter

Incremented (wrapping) on every write through any path (including unmapped and ignored
writes) and NBIC writes, and on reads of ROM, data path, RAMDAC and the controller's long
read. Not on reads of main/video memory, unmapped space, or byte/word controller reads.

### 3.10 Picture (rgba)

Output width × height × 4 bytes. For each row y: if enabled, copy width × 4 bytes from video
memory at y × rowPixels(screen) × 4 (VRAM pixels are R, G, B, X); otherwise zeros. Then every
alpha byte := 255. (Standard: of 1152 pixels per row the first 1120 are shown.)

Performance: the alpha pass may OR each pixel, as a 32-bit word, with the word whose fourth
byte is $FF; that vectorizes. The four bank masks are inline values (no array), read on
every main-memory access.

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

State: clock (ns, 0), owed (thousandths of an instruction), display due and video due (both
1,000,000 ns), display/video blank phase (false). Half periods: display ⌊10^9 / 136⌋ ns
(68 Hz), video ⌊10^9 / 120⌋ ns (60 Hz).

Loop while remaining > 0 (negative input = 0):
1. slice := min(remaining, min(dues) − clock); clock += slice; remaining −= slice.
2. owed += slice × instructionsPerMicrosecond; run ⌊owed / 1000⌋ instructions (3.13); owed :=
   owed mod 1000; total += executed.
3. If clock ≥ display due: displayBlank(phase); toggle phase; due += half period. Same for
   video. (The first event at 1 ms ends a blank; blanking begins at the second.)
Return the instructions executed (idle ones excluded).

### 3.13 Dimension.run(instructions) — execution and idle skipping

1. If idle: if board activity, INT pin and resetRequested are unchanged since idling began
   (activity same, interruptRequest same, no reset requested) → idleInstructions += count,
   return 0. Else idle := false; if count > 2,700, idleInstructions += count − 2,700 and count
   := 2,700 (the waking event is taken to be near the end of the period). **[compat]**
2. If the kernel-screen flag is set and dirbase bit 7 (CS8) is clear: clear the flag;
   kernelRefusesScreen := not describeScreenToKernel().
3. before := activity. left := count. Loop: if resetRequested: clear it, cpu.reset(), set the
   kernel-screen flag again if screen ≠ standard. Stop if left = 0 or the CPU is halted. Else
   left −= cpu.run(board, left) (it returns early on needsAttention).
4. If activity changed or the CPU is halted: quiet calls := 0; return count − left.
5. quiet calls += 1; if fewer than quietNeeded (initially 2): return.
6. Snapshot the CPU; for up to 64 single cycles: cycle; if activity changed, stop; if the CPU
   state equals the snapshot: idle := true, record activity and INT, quietNeeded := 2, return
   count − left.
7. Not found: quiet calls := 0; quietNeeded := min(2 × quietNeeded, 64); return count − left.
   (Instructions cycled during detection are not counted.)

---

## Part 4 — Test files

| Test | Behaviour pinned |
|---|---|
| `dimensionMemoryMap` | Top address bits ignored; 4 MiB bank repeats; banks 16 MiB apart; long at bank end; empty bank reads 0; video memory repeats; vramWrites; dither long/word; unmapped blocks read 0. |
| `dimensionEEPROM` | Byte every 4 addresses on the top lane; 128 KiB repeat; boot bytes every byte; identify $89/$B4; program from the top lane and verify; erase to $FF. |
| `dimensionMemoryController` | CSR0 CS8 at reset; slot ID $12; byte/word reads 0 and word writes ignored; INT pin per flag/mask pairs; reset bit; retrace flags; CSR1 → NBIC status, masked host interrupt; DMA registers with $10B0/$10D0 aliasing; VRAM/DRAM control. |
| `dimensionDataPathAndRAMDAC` | Data path initial $C/$D; register read-back; display offset aliasing; IIC busy for ten polls; Bt463 ID $2A and revision $0A through the 4-byte register stride. |
| `dimensionNBICRegisters` | Bus errors at $E0–$E7; ID bytes; status/mask; accepted and refused writes. |
| `boardKeepsTimeWithTheHost` | 33 instructions/µs; retrace timing at 68/60 Hz; an idle branch loop is skipped until the INT pin changes, then the interrupt is taken. |
| `boardPicture` | 1152-pixel rows, first 1120 shown, alpha forced 255; blanked picture black. |
| `screenSizingAndResetBoundary` | hd: 8 MiB video, 1920-pixel rows; reset keeps memory and restores CS8; zero advance; first retrace at 1 ms. |

Benchmark tests:

| Test | Behaviour pinned |
|---|---|
| `dimensionMemoryTrafficIsStable` | Long, word and byte writes and reads over every main-memory bank (all fitted, and banks [4, 0, 16, 4]) and video memory give fixed checksums, including vramWrites and activity. |
| `dimensionBenchmark` | Opt-in (`MACXT_ND_BENCHMARK=1`): 2,000 rounds of that traffic and 50 1920 × 1080 pictures. Reference (release): memory 14.96 → 14.78 ms, pictures 22.4 → 13.3 ms, same checksums. |

## Part 5 — Not modelled
Video input/output chips and the IIC protocol, JPEG compression, video and memory-controller
DMA, the host's NextBus side beyond NBIC registers, real flash programming semantics (AND of
bits, timing), cache/timing effects of bus cycles.
