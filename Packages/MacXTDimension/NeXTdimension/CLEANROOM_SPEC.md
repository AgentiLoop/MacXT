# NeXTdimension — Clean-Room Behavioural Specification

Subject: the Swift package at `Packages/MacXTDimension/NeXTdimension/` (library product `NeXTdimension`): the
NeXTdimension NextBus board — its address map, main and video memory, memory controller, data
path, Bt463 RAMDAC wiring, Intel 28F010 flash EEPROM, NBIC slot registers, picture
extraction, screen-size support, the `Dimension` wrapper that runs the board's i860 in step
with machine time, including idle-loop skipping, and (since the reorganisation of MacXTCore)
the board as its host sees it: its host addresses, the pace kept between the two processors
and the machines it cannot be fitted to (sections 3.14–3.16, `DimensionSlot.swift`); and the
byte lanes between the board's memory and its i860 (section 3.17), which the `I860` package
relies on and its manual does not describe.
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
| `Sources/NeXTdimension/Dimension.swift` | 294 | `DimensionBoard` (conforms to `I860Bus`): state, the two memory blocks (zeroed 64 MiB main memory and video memory, shared by board copies), address decode, memory controller, data path, flash, NBIC, picture conversion. |
| `Sources/NeXTdimension/DimensionExecution.swift` | 123 | `Dimension` class: board + `I860`, machine-time advance, retrace timing, reset, idle-loop detection, kernel screen patch trigger. |
| `Sources/NeXTdimension/DimensionStorage.swift` | 1 | A comment only: since the Clean Room II implementation the storage is `Dimension.swift`'s. |
| `Sources/NeXTdimension/DimensionScreen.swift` | 72 | `DimensionBoard` extension: row pixels, video memory size, bank sizes, kernel patch, Window Server driver patch (for `Data` and for bytes in memory). Was `ScreenSize.swift` (108 lines) until `ScreenSize` itself moved to the `GuestScreen` module of `MacXTHost`. |
| `Sources/NeXTdimension/DimensionSlot.swift` | 111 | The board as its host sees it: `DimensionBoard`'s host address decode and host byte access, `DimensionUnfit`, `Dimension.fitted`, `DimensionPace` (3.14–3.16). Moved here from `NeXTBus.swift` and `NeXTMachine.swift` of `Packages/MacXTMachine` in the reorganisation of MacXTCore. |
| `Sources/.DS_Store` | 0 | Empty Finder metadata; no role. |
| `Tests/NeXTdimensionTests/DimensionTests.swift` | 196 | Swift Testing; see Part 4. |
| `Tests/NeXTdimensionTests/ScreenTests.swift` | 17 | Swift Testing; see Part 4. |
| `Tests/NeXTdimensionTests/DitherTests.swift` | 79 | Swift Testing: the dither memory; see Part 4. |
| `Tests/NeXTdimensionTests/RegisterBankTests.swift` | 127 | Swift Testing: data-path and memory-controller registers; see Part 4. |
| `Tests/NeXTdimensionTests/LaneTests.swift` | 118 | Swift Testing: section 3.17; see Part 4. |
| `Tests/NeXTdimensionTests/SlotTests.swift` | 151 | Swift Testing: sections 3.14–3.16; see Part 4. |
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
| `var ndIRQ: Bool` | NBIC status AND mask AND $80 ≠ 0: the request the slot hands to the host (3.14). Named `hostInterruptPending` before the renamings of 1732bff and 8954344. |
| `var displayEnabled: Bool` | vramControl bit 0. |
| `mutating func resetRegisters()` | 3.1. |
| `mutating func displayBlank(_ blank: Bool)`, `videoBlank(_:)` | 3.4. |
| `readByte/readWord/longRead(at:)`, `writeByte/writeWord/writeLong(_:at:)` (all mutating) | 3.2–3.3. |
| `mutating func readBootByte(at:) -> UInt8` | ROM region → rom[address AND $1FFFF]; else 0. |
| `func nbicRead(_ register: UInt32) -> UInt8?`; `mutating func nbicWrite(_ value: UInt8, _ register: UInt32) -> Bool` | 3.8. |
| `static func rgba(vram: [UInt8], enabled: Bool, screen: ScreenSize = .standard) -> [UInt8]` | 3.10. |
| `mutating func describeScreenToKernel() -> Bool` | 3.11. |
| `static func describingScreen(_ screen:, inDriver data: inout Data)` | 3.11. |
| `static func describingScreen(_ screen:, inDriver bytes: UnsafeMutableRawBufferPointer)` | 3.11, on bytes where they lie (a disk read straight into guest memory). Same result as the `Data` form on a copy of them. |
| `@inlinable static func address(forHost address: UInt32) -> UInt32?` | 3.14. |
| `@inlinable static func isRegister(_ address: UInt32) -> Bool`; `@inlinable static func isSlotChip(_ address: UInt32) -> Bool` | 3.14. |
| `@inlinable mutating func hostByte(at address: UInt32) -> UInt8?`; `@inlinable mutating func setHostByte(_ value: UInt8, at address: UInt32) -> Bool` | 3.14. |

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

Performance (allowed, not required; the present implementation, written from
`CLEANROOM_II.md`, does neither): the alpha pass may OR each pixel, as a 32-bit word, with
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
   kernel-screen flag again if screen ≠ standard. Stop if left = 0 or the CPU is stopped. Else
   left −= cpu.run(board, left) (it returns early on needsAttention).
4. If activity changed or the CPU is stopped: quiet calls := 0; return count − left.
5. quiet calls += 1; if fewer than quietNeeded (initially 2): return.
6. Snapshot the CPU; for up to 64 single cycles: cycle; if activity changed, stop; if the CPU
   state equals the snapshot: idle := true, record activity and INT, quietNeeded := 2, return
   count − left.
7. Not found: quiet calls := 0; quietNeeded := min(2 × quietNeeded, 64); return count − left.
   (Instructions cycled during detection are not counted.)

### 3.14 The board in its host's address space **[compat]**

No NeXT document for the NextBus or for the board is held; these ranges are what the host's
boot ROM and NeXTSTEP's driver for the board address, and what answers there.

The board sits in slot 2. Two ranges of the host's 32-bit addresses reach it:
- board space: every address whose top four bits are 2 ($20000000–$2FFFFFFF);
- slot space: every address whose top eight bits are $F2 ($F2000000–$F2FFFFFF).

`address(forHost: A)`: board space → A OR $F0000000; slot space → A OR $0F000000; any other A
→ nil. Both results are board addresses as in 3.2 (the two ranges overlap on the board's last
16 MiB: host $2Fxxxxxx and $F2xxxxxx are the same cells).

`isRegister(B)`: B ≥ $FF000000 — the data path, the RAMDAC, the memory controller, the ROM and
the slot's chip, everything but main and video memory. After an access to one the host must
stop the batch of instructions it is running, so that the i860 runs before the host's next
instruction can depend on it (MacXT policy; the machine does it, section 3.2 of
`Packages/MacXTMachine/CLEANROOM_SPEC.md`).

`isSlotChip(B)`: B ≥ $FFFFFFE8 — the last 24 bytes, the registers of the slot's NBIC (3.8).
They are a byte wide to the host: the host reads and writes them a byte at a time, also when
its own access is a word or a long (most significant byte first, at ascending addresses).

`hostByte(at: B)`: slot chip → `nbicRead(B)` (nil where 3.8 says so); else `readByte(at: B)`,
never nil. `setHostByte(v, at: B)`: slot chip → `nbicWrite(v, B)`; else `writeByte(v, at: B)`
and true. nil and false are bus errors for the host. Words and longs outside the slot chip
go to `readWord`/`longRead`/`writeWord`/`writeLong` (3.3) and always answer.

The interrupt: the slot's line to the host is `ndIRQ` (NBIC status AND mask AND $80 ≠ 0;
status bit 7 follows bit 0 of the memory controller's CSR1, 3.5). The host copies it to its
remote-interrupt request after every catch-up (3.15); there is no path the other way.

### 3.15 Pace: the i860 in step with the host **[compat]**

Emulator policy throughout; the only hardware fact is that the i860 has its own clock (33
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
`Packages/MacXTBoard/NeXTcube/CLEANROOM_SPEC.md`); the NeXTstations have none.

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
| `dimensionMemoryMap` | Top address bits ignored; 4 MiB bank repeats; banks 16 MiB apart; long at bank end; empty bank reads 0; video memory repeats; vramWrites; dither long/word; unmapped blocks read 0. |
| `dimensionEEPROM` | Byte every 4 addresses on the top lane; 128 KiB repeat; boot bytes every byte; identify $89/$B4; program from the top lane and verify; erase to $FF. |
| `dimensionMemoryController` | CSR0 CS8 at reset; slot ID $12; byte/word reads 0 and word writes ignored; INT pin per flag/mask pairs; reset bit; retrace flags; CSR1 → NBIC status, masked host interrupt; DMA registers with $10B0/$10D0 aliasing; VRAM/DRAM control. |
| `dimensionDataPathAndRAMDAC` | Data path initial $C/$D; register read-back; display offset aliasing; IIC busy for ten polls; Bt463 ID $2A and revision $0A through the 4-byte register stride. |
| `dimensionNBICRegisters` | Bus errors at $E0–$E7; ID bytes; status/mask; accepted and refused writes. |
| `boardKeepsTimeWithTheHost` | 33 instructions/µs; retrace timing at 68/60 Hz; an idle branch loop is skipped until the INT pin changes, then the interrupt is taken. |
| `boardPicture` | 1152-pixel rows, first 1120 shown, alpha forced 255; blanked picture black. |
| `screenSizingAndResetBoundary` | hd: 8 MiB video, 1920-pixel rows; reset keeps memory and restores CS8; zero advance; first retrace at 1 ms. |

`DitherTests.swift`, `RegisterBankTests.swift` and `LaneTests.swift`:

| Test | Behaviour pinned |
|---|---|
| `ditherTransfersMatchByteModel` | Every offset 0–515 of the data path written and read at each width against a 512-byte model: whole accesses inside the dither memory are its big-endian bytes, others read 0; activity counts every access; no video writes. |
| `ditherSnapshotKeepsIndependentBytes` | A copied board's dither memory is its own. |
| `ditherTransferBenchmark` | Opt-in (`MACXT_ND_BENCHMARK=1`): timing of dither memory traffic. |
| `dimensionRegisterBanksDecodeAndKeepCopies` | Data-path registers at $340–$35C with initial 0, 0, 0, $C, $C, $D, $D; the sixteen DMA registers with the $10B0/$10D0 alias; every other offset of both pages reads 0 (CSR0 2, slot ID $15 for slot 5); byte and word access rules; a copy keeps its registers and shares main memory; `resetRegisters` clears the controller, not the data path. |
| `dimensionRegisterHolesAndIICRemainIndependent` | Writes between registers are dropped; the IIC busy count of ten reads is per copy. |
| `dimensionRegisterBanksBenchmark` | Opt-in (`MACXT_ND_REGISTERS_BENCHMARK=1`): 8192 rounds of 23 register write/read pairs, checksum 404706005258240. |
| `dataLanesAreReversedWithinEightBytes` | 3.17 with the real processor in CS8: byte, word and long loads and stores with BE clear, a 64-bit load and store. |
| `instructionsLieInTheOtherHalfOfTheirEightBytes` | 3.17: code stored by the host at address XOR 4 runs once the ROM has left CS8. |
| `pageTableEntriesLieInTheOtherHalfToo` | 3.17: a two-level translation through entries stored at address XOR 4; the A bit written back there. |

`SlotTests.swift` (sections 3.14–3.16):

| Test | Behaviour pinned |
|---|---|
| `hostAddressesOfTheBoard` | $20000000 → $F0000000, $28001000 → $F8001000, $2FFFFFFF → $FFFFFFFF, $F2000000 → $FF000000, $F2FFFFE8 → $FFFFFFE8; nil for 0, $02000000, $1FFFFFFF, $30000000, $48000000, $F0FFFFE8, $F1FFFFFF, $F3000000, $F4FFFFF0; register and slot-chip boundaries at $FF000000 and $FFFFFFE8. |
| `hostBytesGoToTheBoardOrToItsSlotChip` | A byte stored in main memory through `setHostByte`; ROM byte below the chip; ID bytes $C0 … $01; mask written and read; writes to status and ID refused; `ndIRQ` and status $80 after CSR1 bit 0 with the mask set. |
| `boardNeedsAMachineWithSlots` | `noSlot` without slots; with them, a board with the screen asked for (default standard). |
| `paceTurnsHostInstructionsIntoBoardTime` | `isDue` at 32; nil when nothing is owed; 100 instructions × 3 cycles at 25 MHz = 12,000 ns (to retrace 988,000); the carry: eleven single instructions at 33 MHz are 1,000 ns; a host count below syncedAt changes nothing. |
| `instructionsPassedOverAreRestOnlyWhileTheBoardRestsToo` | Passed-over instructions return 0 while the board works; once it idles they are returned, summed, once. |
| `batchIsShortWhileTheBoardWorksAndRunsToTheRetraceWhileItIdles` | 512 for no board and for a working board; 8,333 for an idle board 1 ms from its retrace at 25 MHz; 512 again 10,000 ns from it. |
| `paceStopsAtAKernelThatCannotBeGivenTheScreen` | hd board leaving CS8 with no kernel: `screenRefused`, syncedAt not advanced by the refused call; the standard screen is never refused. |
| `driverPatchReachesBytesReadStraightIntoMemory` | The raw-bytes form of `describingScreen` gives the same bytes as the `Data` form and leaves other bytes alone. |

Benchmark tests:

| Test | Behaviour pinned |
|---|---|
| `dimensionMemoryTrafficIsStable` | Long, word and byte writes and reads over every main-memory bank (all fitted, and banks [4, 0, 16, 4]) and video memory give fixed checksums, including vramWrites and activity. |
| `dimensionBenchmark` | Opt-in (`MACXT_ND_BENCHMARK=1`): 2,000 rounds of that traffic and 50 1920 × 1080 pictures. Reference (release): memory 14.96 → 14.78 ms, pictures 22.4 → 13.3 ms, same checksums. |

## Part 5 — Not modelled
Video input/output chips and the IIC protocol, JPEG compression, video and memory-controller
DMA, the host's NextBus side beyond the NBIC registers and the address decode of 3.14 (no bus
arbitration, no other slot, no interrupt from the host to the board), real flash programming
semantics (AND of bits, timing), cache/timing effects of bus cycles.
