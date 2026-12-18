# NeXTdimension — Clean Room II specification

| | |
|---|---|
| Module | `NeXTdimension` (target in `Packages/MacXTDimension/Package.swift`, sources in `NeXTdimension/Sources/NeXTdimension/`) |
| Basis | Observed behaviour of the implementation at tag `checkpoint-20261215-150755`, and its tests |
| Supersedes | `CLEANROOM_SPEC.md` (Clean Room I). Do not use the Clean Room I document when reimplementing. |
| Audience | An implementer who has not read and will not read the module's current or earlier sources, `CLEANROOM_SPEC.md`, or any `_org` copy |

## 1. Rules for the implementer

1. Work only from this document, the public interface in section 3, and the hardware facts in
   section 2. Do not open the module's current sources, its git history or Clean Room I.
2. Only section 3 is fixed word for word. How state is stored, what private helpers exist,
   how the files are organised, and what things are called inside them are yours to choose.
   Do not try to guess the earlier layout.
3. The test vectors in section 6 are the acceptance test. Package tests, a differential run
   against the checkpoint build and the five headless boots must all agree.
4. Items marked **[compat]** are emulator policy, not documented hardware. Reproduce them.
5. The i860 processor is the external package `I860` (`../../../I860`), the colour RAMDAC
   is `Bt463RAMDAC` from `MacXTChips` and the screen size type is `ScreenSize` from
   `GuestScreen` (`MacXTHost`). Use them as they are; this document specifies only the
   board around them.

## 2. What the device is

The NeXTdimension is a NeXTbus card for the NeXTcube: a 24-bit colour frame buffer driven by
its own Intel i860 RISC processor, which runs a small PostScript-imaging kernel loaded by the
host. On the card are up to 64 MiB of i860 main memory in four banks, 4 MiB of video memory
(1152 × 832 pixels of 32 bits, 1120 × 832 shown), a 128 KiB Intel 28F010 flash EEPROM holding
the board ROM, a data-path chip (dither memory, display registers, an IIC bus for the video
encoder), a Brooktree Bt463 RAMDAC, a memory controller whose CSR0 carries the i860's reset,
boot-mode (CS8) and interrupt bits, and an NBIC chip that connects the card to the host's slot
space and carries the card's interrupt to the host. The card's memory is laid out in the
host's byte order and the little-endian i860 reaches it through reversed byte lanes (4.13).

The module has two layers:
- `DimensionBoard` — the card's address map as both the i860 and the host see it. It
  implements `I860Bus`.
- `Dimension` — a board plus its i860 kept in step with machine time: it runs the processor at
  a fixed rate, produces the 68 Hz display and 60 Hz video retrace signals, and stops running a
  guest that is spinning in an idle loop until something could wake it.

The emulator also lets the card drive a larger picture (1920 × 1080). For that it grows video
memory and patches a few screen constants in the loaded i860 kernel and in the host Window
Server driver.

## 3. Public interface (fixed)

```swift
import Bt463RAMDAC
import Foundation
import GuestScreen
import I860

// Declared in GuestScreen (MacXTHost) since the reorganisation, shown here for reference:
public struct ScreenSize: Hashable, Codable, Sendable {
    public let width: Int
    public let height: Int
    public init(width: Int, height: Int)
    public static let standard = Self(width: 1120, height: 832)
    public static let hd = Self(width: 1920, height: 1080)
    public static let all: [Self] = [.standard, .hd]
    public var name: String { get }      // "1120 × 832"  (U+00D7 with a space each side)
    public var option: String { get }    // "1120x832"
}

public struct DimensionBoard: I860Bus {
    public static let defaultBanks = [16, 16, 0, 0]
    public static let nbicID: UInt32 = 0xC000_0001

    public let screen: ScreenSize
    public let rowPixels: Int
    public let vramBytes: Int

    public private(set) var vramWrites = 0
    public private(set) var activity = 0
    public var resetRequested = false

    public var csr0: UInt32 { get }
    public var vramControl: UInt32 { get }
    public var needsAttention: Bool { get }
    public private(set) var interruptRequest = false
    public var ndIRQ: Bool { get }                 // was hostInterruptPending
    public var displayEnabled: Bool { get }

    public init(rom: Data, slot: Int = 2, banks: [Int] = DimensionBoard.defaultBanks, screen: ScreenSize = .standard)
    public mutating func resetRegisters()
    public mutating func displayBlank(_ blank: Bool)
    public mutating func videoBlank(_ blank: Bool)

    public var ram: [UInt8] { get }
    public var vram: [UInt8] { get }
    public func withVideoMemory<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R
    public func withMainMemory<R>(_ body: (UnsafeMutableRawBufferPointer) throws -> R) rethrows -> R
    public static func rgba(vram: [UInt8], enabled: Bool, screen: ScreenSize = .standard) -> [UInt8]

    // I860Bus
    public mutating func readByte(at address: UInt32) -> UInt8
    public mutating func readWord(at address: UInt32) -> UInt16
    @inline(__always) public mutating func longRead(at address: UInt32) -> UInt32
    public mutating func writeByte(_ value: UInt8, at address: UInt32)
    public mutating func writeWord(_ value: UInt16, at address: UInt32)
    public mutating func writeLong(_ value: UInt32, at address: UInt32)
    public mutating func readBootByte(at address: UInt32) -> UInt8
    // readIO / writeIO / interruptAcknowledge / specialCycle: the I860 package's defaults

    // NBIC
    public func nbicRead(_ register: UInt32) -> UInt8?
    public mutating func nbicWrite(_ value: UInt8, _ register: UInt32) -> Bool
}

public extension DimensionBoard {
    static let videoRowPixels = 1152
    static func rowPixels(_ screen: ScreenSize) -> Int
    static func videoMemoryBytes(_ screen: ScreenSize) -> Int
    static func banks(_ screen: ScreenSize) -> [Int]
    mutating func describeScreenToKernel() -> Bool
    static func describingScreen(_ screen: ScreenSize, inDriver data: inout Data)
    static func describingScreen(_ screen: ScreenSize, inDriver bytes: UnsafeMutableRawBufferPointer)
}

// The board as its host sees it (section 5; added in the reorganisation of MacXTCore).
public extension DimensionBoard {
    @inlinable static func address(forHost address: UInt32) -> UInt32?
    @inlinable static func isRegister(_ address: UInt32) -> Bool
    @inlinable static func isSlotChip(_ address: UInt32) -> Bool
    @inlinable mutating func hostByte(at address: UInt32) -> UInt8?
    @inlinable mutating func setHostByte(_ value: UInt8, at address: UInt32) -> Bool
}

public enum DimensionUnfit: Error, Equatable, Sendable {
    case noSlot
    case screenRefused
}

public extension Dimension {
    static func fitted(rom: Data, screen: ScreenSize = .standard, hasSlots: Bool) throws -> Dimension
}

public struct DimensionPace: Sendable {
    @inlinable public static var interval: Int { get }     // 32
    @inlinable public static var busyBatch: Int { get }    // 512
    public private(set) var syncedAt = 0
    public init()
    @inlinable public func isDue(at instructions: Int) -> Bool
    public mutating func passedOver(_ count: Int)
    public mutating func catchUp(_ board: Dimension, to instructions: Int,
                                 cyclesPerInstruction: Int, clockMHz: Int) throws -> Int?
    @inlinable public static func batchCap(_ board: Dimension?, idle: Bool,
                                           cyclesPerInstruction: Int, clockMHz: Int) -> Int
}

public final class Dimension: @unchecked Sendable {
    public var cpu = I860()
    public var board: DimensionBoard
    public var instructionsPerMicrosecond = 33
    public private(set) var kernelRefusesScreen = false
    public private(set) var idleInstructions = 0
    public var idle: Bool { get }
    public init(rom: Data, slot: Int = 2, banks: [Int]? = nil, screen: ScreenSize = .standard)
    public var nanosecondsToRetrace: Int { get }
    public func reset()
    @discardableResult public func advance(nanoseconds: Int) -> Int
    @discardableResult public func run(instructions count: Int) -> Int
}
```

`ScreenSize`'s `Codable` form is the synthesised one (keys `width`, `height`).

## 4. Programming model

### 4.1 Geometry

- `rowPixels(s)` = 1152 for `.standard`, otherwise `s.width`.
- `videoMemoryBytes(s)` = the smallest power of two that is at least 4 MiB and at least
  rowPixels(s) × 4 × s.height + 16. (Standard and HD: 4 MiB and 8 MiB.)
- `banks(s)` = `defaultBanks` for `.standard`, otherwise four banks of 16.
- A board's `screen`, `rowPixels` and `vramBytes` are fixed at `init` from the `screen`
  argument.

### 4.2 Construction, storage and copies

`init(rom:slot:banks:screen:)`:
- **[compat]** `banks` must have exactly four entries, each 0, 4 or 16 (MiB); anything else
  traps with the message "NeXTdimension banks are four of 0, 4 or 16 MiB".
- The flash takes the first 128 KiB of `rom`, padded with zero bytes if shorter.
- Main memory storage is 64 MiB (four 16 MiB slots whether fitted or not) and video memory
  storage `vramBytes`; both start zeroed. If they cannot be allocated, the process stops.
- Slot ID register = `slot` | $10. CSR0 = $002 (CS8: the i860 boots from the flash byte by
  byte). All other registers as in 4.5–4.8.

**Copies.** Main and video memory are shared by every copy of a `DimensionBoard` (a write
through one copy is seen by all). Everything else — registers, dither memory, flash, RAMDAC,
counters — is per copy. `withMainMemory` hands out a mutable view of the shared 64 MiB;
`withVideoMemory` a read-only view of the `vramBytes`; `ram` and `vram` return copies of them.

### 4.3 Address map

Every address, from the i860 or the host, is first given its top four bits set (A | $F000_0000);
the host's slot views therefore land on the same map. With B the resulting address:

| B | Device |
|---|---|
| $F8xxxxxx–$FBxxxxxx | main memory bank (B >> 24) AND 3 |
| $FExxxxxx | video memory, index B AND (vramBytes − 1) (repeats through the 16 MiB) |
| $FFF0xxxx–$FFFFxxxx | flash, cell (B >> 2) AND $1FFFF |
| $FF00xxxx | data path, offset B AND $FFF (repeats every 4 KiB) |
| $FF20xxxx | RAMDAC, register (B >> 2) AND 3 |
| $FF80xxxx | memory controller, offset B AND $3FFF (repeats every 16 KiB) |
| anything else | nothing: reads 0, writes vanish |

**Main memory.** A bank of 0 MiB is nothing. A fitted bank of size S maps to storage index
(bank × 16 MiB) + (B AND (S − 1)); a 4 MiB bank therefore repeats four times in its 16 MiB.
Words and longs are big-endian and may be unaligned. **[compat]** The access uses the storage
bytes that follow the index even if they lie past the end of the bank (a long at
$F8FFFFFE writes the first two bytes of bank 1; a long at the top of a 4 MiB bank spills into
the unmapped part of its slot). Only an access that would pass the end of the 64 MiB storage
reads 0 / is dropped.

**Video memory.** Big-endian, unaligned allowed; an access passing the end of `vramBytes`
reads 0 / is dropped. Every write that is stored adds 1 to `vramWrites` (wrapping).

**Byte-wide devices** (flash, RAMDAC) sit on the top byte lane: a byte read returns the byte,
a word read returns it shifted left 8, a long read shifted left 24; a write of any width sends
the top byte of the value.

**Data path.** Offsets where the whole access fits below 512 address the 512-byte dither
memory (big-endian, unaligned allowed). Any other offset — including an access that starts
below 512 but runs past it — goes to the registers (4.6): a read returns the register value
truncated to the access width (its **low** bits, not a top lane), a write stores the value
zero-extended to 32 bits.

**Controller.** Only long accesses do anything; byte and word reads return 0 and byte and word
writes are dropped (4.5).

### 4.4 The activity counter

`activity` is a wrapping counter that tells `Dimension` whether the guest touched anything
outside plain memory. It increases by 1 for:
- every write of any width to any address (stored, ignored or unmapped alike);
- every read of the flash, data path (dither or registers) or RAMDAC;
- every `nbicWrite`;
- a CSR0 change caused by `displayBlank`/`videoBlank` while "watched" (4.5).

It does **not** increase for reads of main memory, video memory, the controller, or unmapped
space, for `readBootByte`, or for `nbicRead`. **[compat]**

### 4.5 Memory controller

| Offset | Register | Long read | Long write |
|---|---|---|---|
| $0000 | CSR0 | value | if bit 0 is set: `resetRequested` := true and CSR0 := value without bit 0; else CSR0 := value |
| $0010 | CSR1 | value | CSR1 := value; NBIC status bit 7 := value bit 0 (card interrupts host) |
| $0020 | CSR2 | value | store |
| $0030 | slot ID | value | store |
| $1000 + $10·n, n = 0…15 | DMA register n | value | store; **n = 13 is the same register as n = 11** |
| $2000 | VRAM control | value | store |
| $3000 | DRAM control | value | store |
| other | — | 0 | ignored |

`csr0` and `vramControl` expose those registers; `displayEnabled` = VRAM control bit 0;
`needsAttention` = `resetRequested`.

**INT pin.** `interruptRequest` is true when one of the four interrupt flags in CSR0 is set
together with the mask bit just below it: ($08 & $04), ($20 & $10), ($80 & $40), ($400 & $200).
It is recomputed whenever any controller register changes (including by reset and retrace).

**Retrace.** `displayBlank(true)` sets CSR0 bits $180 (display interrupt flag and blanking);
`displayBlank(false)` clears $100 only (the flag stays until software clears it).
`videoBlank(true)` sets $C00; `videoBlank(false)` clears $800 only.

**Watched CSR0 [compat].** A long read of controller offset 0 (any alias, e.g. $FF804000) marks
CSR0 as watched. If a retrace call actually changes CSR0 while it is watched, `activity`
increases by 1 and the mark is removed. A change while not watched does not count. This wakes a
guest that sleeps polling CSR0 without waking other sleepers.

`resetRegisters()`: all controller registers back to power-on values except the slot ID (so
CSR0 = $002), NBIC status and mask 0, the flash leaves any command mode, `resetRequested`
false. Dither memory, data-path registers, the RAMDAC, both counters, the watched mark and all
memory are kept.

### 4.6 Data-path registers

| Offset | Read | Write |
|---|---|---|
| $300–$33C, multiple of 4 | the display-offset register (one register for the whole range) | display offset := value |
| $340, $344, $348, $350, $354, $358, $35C | register; power-on values 0, 0, 0, $C, $C, $D, $D | store |
| $360 | IIC status: while busy, returns $8000_0000 and uses up one busy read; else 0 | IIC busy := 10 reads |
| $364 | 0 | IIC busy := 10 reads |
| anything else (including $34C and unaligned offsets) | 0 | ignored |

**[compat]** Ten busy reads model one IIC byte frame: start, eight data bits, acknowledge.

### 4.7 Flash (Intel 28F010 subset)

The flash has a command byte, 0 at power-on. Reading cell c:

| Command | Read result |
|---|---|
| $00 | the cell |
| $90 | $89 for cell 0 (Intel), $B4 for every other cell (28F010) |
| $A0 | the cell, and the command returns to 0 |
| $C0 | the last programmed cell's value, and the command returns to 0 |
| anything else | 0 |

Writing byte v to cell c: in command $40, the cell becomes v exactly (no AND with the old
contents), it becomes the "last programmed" cell, and the command returns to 0. In command $20,
writing $20 erases every cell to $FF and the command stays $20. Any other write makes v the new
command.

`readBootByte(at:)`: if the address maps to the flash, returns cell (A AND $1FFFF) directly —
one byte per address, no command mode, no top lane; otherwise 0. The i860 fetches its boot code
through this while CS8 is set.

### 4.8 NBIC

Register number r = `register` AND $1F (the host passes whole slot addresses).
- `nbicRead`: r 0–7 → nil (the host turns it into a bus error); 8 → status; $0C → mask;
  $10, $14, $18, $1C → the bytes of `nbicID` from most significant ($C0, $00, $00, $01);
  anything else → 0. Reading has no side effect.
- `nbicWrite` (always counts as activity): r = $0C sets the mask and returns true; r = $0D,
  $0E, $0F return true and change nothing; any other r returns false.
- `ndIRQ` (earlier `hostInterruptPending`) = status bit 7 AND mask bit 7.

### 4.9 Picture

`rgba(vram:enabled:screen:)` returns width × height × 4 bytes. Row y is the `width × 4` bytes
of `vram` starting at y × rowPixels(screen) × 4 when `enabled`, or zeros when not. Video memory
pixels are R, G, B, X; in the output the fourth byte of every pixel is $FF. A zero-area screen
gives an empty array. **[compat]** If `vram` is too short for the picture the process stops.

### 4.10 Teaching guest software a bigger screen

**`describeScreenToKernel()`** — run once the i860 kernel is in main memory. Let
E = vramBytes >> 16 and R = rowPixels. If E or R × 4 exceed $FFFF return false. The kernel
contains five instructions with the standard screen built in:

| Instruction word | New low 16 bits |
|---|---|
| $EC150040 | E |
| $EC130040 | E |
| $E4151200 | R × 4 |
| $E41C0480 | R |
| $E4100480 | R |

Search the first 1 MiB of main-memory storage (storage index 0…$FFFFF, aligned big-endian
words, regardless of the bank setup). Only if each of the five words occurs exactly once,
replace the low 16 bits of each occurrence and return true; otherwise change nothing and return
false. (For `.standard` the replacements equal the originals.)

**`describingScreen(_:inDriver:)`** — patches the host Window Server driver as it is read from
disk. If width or height is $8000 or more, do nothing. Otherwise find every occurrence of the
ten bytes `48 78 03 40 48 78 04 60 42 A7` (push 832, push 1120, push 0) that is immediately
followed by `2F 02 2F 0A` or by `32 42 2F 09 2F 0A`, and in each, overwrite bytes 2–3 with the
height and bytes 6–7 with the width, big-endian. Occurrences followed by anything else are left
alone. Matching is done against the data as it was before any replacement.

### 4.11 `Dimension`: time

`init`: the board is built with `banks ?? banks(screen)`; the processor is reset; a
"kernel wants the screen" flag is set when `screen` is not standard.

The class keeps a clock in nanoseconds (0 at start) and two retrace beams:

| Beam | Half period (integer ns) | First event | Board call |
|---|---|---|---|
| display, 68 Hz | 1 000 000 000 / 136 = 7 352 941 | 1 000 000 | `displayBlank` |
| video, 60 Hz | 1 000 000 000 / 120 = 8 333 333 | 1 000 000 | `videoBlank` |

At each event a beam reports its current state and then flips it; the state starts at
"showing", so the first event (at 1 ms) calls `…Blank(false)`, the next `…Blank(true)`, and so
on, each event one half period after the prior.

`nanosecondsToRetrace` = (earliest next event) − clock.

`advance(nanoseconds: n)` (negative n counts as 0): repeatedly take a slice up to the earliest
next event or the end of n; move the clock by the slice; add slice × `instructionsPerMicrosecond`
to an owed amount in thousandths of an instruction; `run` the whole instructions owed, keeping
the fraction; then, if the display event is due, deliver it, then likewise video. Returns the
sum of what `run` returned. The instruction rate is read at each slice.

### 4.12 `Dimension`: running and idling

`run(instructions: k)` returns instructions actually executed:

1. **Asleep.** If the guest was put to sleep (below) and since then `activity` has not changed,
   `interruptRequest` has not changed, and no reset was requested: add k to
   `idleInstructions` and return 0. Otherwise wake up; **[compat]** of k, only the last
   2 700 are run (the excess is added to `idleInstructions`), on the assumption that the wake-up
   happened late in the period.
2. **Kernel screen.** If the flag "kernel wants the screen" is set and the i860's `dirbase`
   bit $80 (CS8) is clear — the kernel now runs from RAM — clear the flag and set
   `kernelRefusesScreen` to the opposite of `board.describeScreenToKernel()`.
3. **Execute.** Repeat: if `board.resetRequested`, clear it, reset the processor and set the
   "kernel wants the screen" flag again for a non-standard screen; stop if the budget is spent
   or the processor is halted; otherwise `cpu.run(memory: &board, instructions: left)` and
   subtract what it executed. (`needsAttention` makes the i860 stop early so a requested reset
   is taken promptly.)
4. **Idle detection.** If `activity` changed during step 3 or the processor is halted, the
   count of quiet runs becomes 0. Otherwise it goes up by one, and when it reaches a threshold
   (initially 2) the guest is examined: keep a copy of the processor state and single-step
   with `cpu.cycle(memory: &board)` up to 64 times, stopping early if `activity` changes. If
   the processor ever returns to exactly the saved state (`hasSameState(as:)`) the guest is
   asleep: remember the current `activity` and `interruptRequest`, reset the threshold to 2.
   If not, the quiet count becomes 0 and the threshold doubles, up to 64. The examining cycles
   really execute (they advance the processor and its `executed` count) but are not included
   in the return value.

`idle` is true while asleep.

`reset()` (the card's reset button): `board.resetRegisters()`, processor reset, the "kernel
wants the screen" flag re-armed for a non-standard screen, not asleep, quiet count 0. Memory,
clock, beams, `idleInstructions`, `kernelRefusesScreen` and the idle threshold are kept.

### 4.13 The byte lanes between the i860 and the board **[compat]**

Nothing in this section is in Intel's manual, and no NeXT document for the board is held. It
is the board's wiring, known from what makes the board's ROM and NeXT's i860 kernel run and
from how the host loads that kernel. The `I860` package depends on it and marks each place
"Not from the manual" (`MemoryAccess.swift`, `AddressTranslation.swift`,
`InstructionFetch.swift`, `MemoryInstructions.swift`, `Bus.swift`); this section is what
those notes refer to. The
package's own statement of the same rules is its `Documentation/Clean-room-specification.md`,
sections 7.2, 8.2, 8.5 and 8.6.

The board's memory is one array of bytes in the host's order: `longRead(at: B)` is the long
whose most significant byte is byte B, for the host and for the i860 alike (4.3). The i860's
data bus is 64 bits wide, and the board joins its eight byte lanes to that memory in reverse
order within each aligned eight bytes: **the byte the processor calls address P is the
board's byte P XOR 7.** Everything below follows from that one fact and from the manual's own
rules.

| What the processor does at its physical address P | What the board is asked |
|---|---|
| loads or stores 8 bits, BE clear (little-endian, the state after reset) | the byte at P XOR 7 |
| 16 bits, BE clear | the word at P XOR 6 |
| 32 bits, BE clear | the long at P XOR 4 |
| the same three with BE set | at P itself: the manual (page 3-5) complements the low three address bits in big-endian mode, and the wiring complements them again |
| a 64-bit operand (P a multiple of 8) | low word: the long at P + 4; high word: the long at P |
| a 128-bit operand (`fld.q`, `fst.q`, and `pfld.q` on the N11; P a multiple of 16) | word k, 0 the lowest: the long at P + 4 × (k XOR 1) |
| `pst.d` storing only some of its eight bytes | operand byte i (0 the lowest) is the byte at P + 7 − i |
| fetches the instruction pair at P (a multiple of 8) outside CS8 | the instruction at P is the long at P + 4, the instruction at P + 4 the long at P |
| reads a page directory or page table entry at E, or writes it back with the A bit | the long at E XOR 4 |
| N11 `ldio`/`stio` on port P | as a load or store of that width |
| fetches in CS8 mode (the boot ROM, 4.7) | `readBootByte(at: P + k)` for k = 0…7, byte k being bits 8k…8k + 7 of the pair; the board answers flash cell (address AND $1FFFF): one cell per address, no reversal, since the 8-bit boot cycles use one lane |

Rules that go with the table:
- Words and longs are whole big-endian quantities of the board; only their address is
  changed, their bytes are not swapped a second time.
- 64- and 128-bit operands, instruction fetches and page table entries do not look at BE (the
  manual: a fetch is not a load; the wide operands and the tables are the `I860` package's
  rule, its sections 8.5 and 8.2).
- The host's consequence: to put the long V where a little-endian i860 will find it at its
  address X, the host writes V as a big-endian long at board address X XOR 4. NeXT's loader of
  the board's kernel does this, which is why 4.10 finds the kernel's instructions as aligned
  big-endian longs of main memory.

Tested here by `LaneTests.swift` (vectors 57–59), with the board and the processor themselves;
in the `I860` package by its `TestBus.load` and `writeLittleLong`, which store at address XOR
4. A wrong lane would stop the board's ROM at its first load.

## 5. The board as its host sees it

Until the reorganisation of MacXTCore this section only described what MacXT's bus and
machine did around the module. The rules are the board's, so the module now holds them
(`DimensionSlot.swift`); the machine keeps only what is its own: its flags, its counters and
its errors. No NeXT document for the NextBus or the board is held; everything here is
**[compat]**.

### 5.1 Host addresses

The board is in slot 2. `address(forHost: A)`: top four bits of A = 2 (board space,
$2xxxxxxx) → A OR $F0000000; top eight bits = $F2 (slot space) → A OR $0F000000; else nil.
`isRegister(B)`: B ≥ $FF000000. `isSlotChip(B)`: B ≥ $FFFFFFE8 (the NBIC of section 4.8,
which the host reaches a byte at a time whatever the width of its access).
`hostByte(at: B)`: slot chip → `nbicRead(B)`, else `readByte(at: B)`.
`setHostByte(v, at: B)`: slot chip → `nbicWrite(v, B)`, else `writeByte(v, at: B)` and true.
nil and false are bus errors for the host.

What the machine does with them (`NeXTBus` in `Packages/MacXTMachine`): it asks
`address(forHost:)` only when it has a board, after its own memory, ROM and video; an access
to a register ends the batch of host instructions being run; bytes go through
`hostByte`/`setHostByte`; words and longs outside the slot chip go to the board's
word and long methods, inside it they are done as bytes; a host write to the board while the
board idles ends the host's batch too. `syncSlotInterrupt` copies `ndIRQ` to the host's
remote-interrupt request.

### 5.2 Pace

A `DimensionPace` holds: syncedAt = 0, carry = 0, passed over = 0.

`catchUp(board, to: n, cyclesPerInstruction: c, clockMHz: f)`:
1. behind = n − syncedAt; if behind ≤ 0 return nil, nothing changes.
2. scaled = behind × c × 1000 + carry; carry = scaled mod f.
3. work = `board.advance(nanoseconds: scaled div f)`.
4. If `board.kernelRefusesScreen`: throw `DimensionUnfit.screenRefused` (syncedAt and passed
   over unchanged).
5. syncedAt = n; result = passed over if work = 0, else 0; passed over = 0.

`passedOver(k)` adds k. `isDue(at: n)` = n − syncedAt ≥ 32.
`batchCap(board, idle, c, f)` = 512 if board is nil or idle is false, else
max(512, `board.nanosecondsToRetrace` × f div (c × 1000)).

What the machine does with them (`NeXTMachine`): c = 4 and f = the clock its device time is
counted with (50, turbo 66, and 25 in a non-turbo boot ROM). It catches up before a batch
when `isDue`, after every run, and before every instruction of its stepwise loop; a returned
number is added to its rest time, and then it notes `board.idle` for the bus; it caps every
batch with `batchCap`; it calls `passedOver` for idle-loop instructions it skips; it makes a
new `DimensionPace` and calls `reset()` at machine reset. `Emulator` and the headless runner
read `vramWrites`, `displayEnabled`, `withVideoMemory`, `rowPixels`, `screen` and `rgba` to
show the card's picture; `N10Clock` (MacXTPlus) sets `instructionsPerMicrosecond`.

### 5.3 Unfit

`Dimension.fitted(rom:screen:hasSlots:)` throws `DimensionUnfit.noSlot` when `hasSlots` is
false, else returns `Dimension(rom: rom, screen: screen)`. The machine asks its board's facts
whether it has NextBus slots (the NeXTcube and NeXTcube Turbo do) and reports `noSlot` as its
own `needsCube`, `screenRefused` as its own `dimensionScreenUnsupported`. For a non-standard
screen the machine applies `describingScreen` to everything read from SCSI disks (the `Data`
form) or the paravirtual block device (the bytes form).

## 6. Test vectors

Unless stated, ROM = 128 KiB whose byte i is i AND $FF, slot 2, default banks.

| # | Steps | Expected |
|---|---|---|
| 1 | banks [16,16,0,4]: `writeLong($11223344, $F8FFFFFE)`; `longRead($F8FFFFFE)`, `readWord($F9000000)`, `longRead($F8FFFFFC)` | $11223344, $3344, $00001122 |
| 2 | same board: `writeLong($AABBCCDD, $FB3FFFFE)`; `longRead($FB3FFFFE)`, `readWord($FB000000)`, `readWord($FB400000)`, `longRead($FBFFFFFE)` | $AABBCCDD, 0, 0, $AABBCCDD |
| 3 | `writeLong($55667788, $38000000)`; `longRead($F8000000)`, `longRead($08000000)` | $55667788 twice |
| 4 | activity across: 4 reads (RAM, VRAM, CSR0, $FC000000); then flash byte, data-path long, RAMDAC byte reads; then `writeLong(1, $FC000000)`, `writeWord(1, $FF800010)` | +0; +3; +2; CSR1 still 0 |
| 5 | `longRead` $FF804000, $FF804030, $FF80C030, $FF810000 | $2, $12, $12, 0 |
| 6 | `readByte($FF000350)`, `readWord($FF000358)`, `longRead($FF000F50)`, `longRead($FF001350)` | $0C, $000D, 0, $0000000C |
| 7 | `writeLong($01020304, $FF0001FE)`; `readWord($FF0001FE)`, `longRead($FF0001FE)`; `writeLong(…, $FF00034C)`, read back | 0, 0; 0 |
| 8 | flash: write $40 to $FFF00000, $5A to $FFF00040; `readByte($FFF00040)`, `readBootByte($FFF00010)` | $5A, $5A |
| 9 | then $20, $20 to $FFF00000; read $FFF00040; boot byte $FFF00010 | 0 (command still $20); $FF |
| 10 | then $40 (→ command), read $FFF00040; then $00 (programs cell 0), read $FFF00040 | 0; $FF |
| 11 | then $90; read bytes $FFF00000, $FFF00004; long $FFF00000; `resetRegisters()`, read $FFF00004 | $89, $B4, $89000000; $FF |
| 12 | `readBootByte` $0FF00005, $FFEF0005 (erased flash) | $FF, 0 |
| 13 | ROM = [1,2,3]: `readByte` $FFF00008, $FFF0000C | $03, $00 |
| 14 | slot 4: `longRead($FF800030)`, `csr0`, `interruptRequest` | $14, $2, false |
| 15 | `displayBlank(true)` | CSR0 $182; activity +0 (not watched) |
| 16 | `longRead($FF800000)`; `displayBlank(false)`; again `displayBlank(false)`; `videoBlank(true)` | CSR0 $82, activity +1; then CSR0 $C82, no further activity |
| 17 | CSR0 writes $08, $0C, $04, $20, $30, $80, $C0, $400, $600 | INT pin false, true, false, false, true, false, true, false, true |
| 18 | `writeLong($41, $FF800000)` | CSR0 $40; `resetRequested` and `needsAttention` true; INT false |
| 19 | `resetRegisters()` | CSR0 $2; `resetRequested` false; slot ID unchanged |
| 20 | `writeLong(3, $FF800010)`; `nbicRead($F4FFFFE8)`; `ndIRQ` | $80; false |
| 21 | `nbicWrite($80, $FFFFFFEC)`; pending; `nbicRead` of r = 0, 7, 8, 9, $C, $10, $11, $14, $18, $1C, $1F | true, true; nil, nil, $80, 0, $80, $C0, 0, 0, 0, $01, 0 |
| 22 | `nbicWrite` at r = $00, $08, $0B, $10, $1F | false each |
| 23 | write $1000 + $10·i := i × $1111 for i = 0…15; read $1010, $10F0, $10B0, $10D0 | $1111, $FFFF, $DDDD, $DDDD |
| 24 | data path: `writeLong(1, $FF000360)`; 11 reads of $FF000360 | $80000000 ten times, then 0 |
| 25 | `writeLong(7, $FF000320)`; read $FF000300, $FF00033C | 7, 7 |
| 26 | RAMDAC: `writeByte(0, $FF200000)`, `writeByte(2, $FF200004)`, `readByte($FF200008)`; `writeLong($20000000, $FF200000)`, `longRead($FF200008)` | $2A; $0A000000 |
| 27 | `rgba` of 8 MiB VRAM with pixel 0 = 1,2,3,4 and pixel 1920 = 5,6,7,8, `.hd`, enabled | 8 294 400 bytes; [1,2,3,255]; second row starts [5,6,7,255] |
| 28 | `rgba` standard, 4 MiB VRAM: bytes 0–7 = FF 80 40 00 01 02 03 04; pixel 1151 = 09 09 09 09; pixel 1152 = 10 20 30 40; enabled, then disabled | 3 727 360 bytes; [FF,80,40,FF,01,02,03,FF]; output pixel 1120 = [10,20,30,FF]; output pixel 1119 = [0,0,0,FF]; disabled pixel 0 = [0,0,0,FF] |
| 29 | `ScreenSize.standard.name`, `.hd.option`; `videoMemoryBytes` standard, hd, 2048 × 1100; `banks(.hd)`; `rowPixels` standard, 1120 × 900 | "1120 × 832", "1920x1080"; 4 194 304, 8 388 608, 16 777 216; [16,16,16,16]; 1152, 1120 |
| 30 | `describingScreen(.hd)` on `00 48 78 03 40 48 78 04 60 42 A7 2F 02 2F 0A 48 78 03 40 48 78 04 60 42 A7 2F 03` | first group becomes `48 78 04 38 48 78 07 80`; the second (tail `2F 03`) unchanged |
| 31 | width $8000 on a valid group; then 1280 × 1024 | unchanged; `48 78 04 00 48 78 05 00` |
| 32 | `.hd` board; the five kernel words at $F8000100 + 8k; `describeScreenToKernel()` | true; words $EC150080, $EC130080, $E4151E00, $E41C0780, $E4100780 |
| 33 | as 32 plus a second $E4151200 at $F8001000 | false; $EC150040 unchanged |
| 34 | as 32 but the fifth word at $F8100020 (beyond 1 MiB) | false |
| 35 | `Dimension` with reset code [branch −1, nop] at $FFFFFF00 (bytes least significant first): `nanosecondsToRetrace`, rate, `idle`, `vramBytes`, `rowPixels` | 1 000 000, 33, false, 4 194 304, 1152 |
| 36 | `advance(999_000)` | returns 32 968; `cpu.executed` 32 968; idle 0; to retrace 1000; CSR0 $2 |
| 37 | `advance(2_000)` | to retrace 7 351 941; CSR0 $2 (the first events unblank) |
| 38 | `advance(7_350_000)`; `advance(1_000)` | to retrace 1941, then 941; CSR0 $2 |
| 39 | `advance(1_000_000)` | CSR0 $D82; to retrace 6 353 882 |
| 40 | `advance(7_000_000)` | CSR0 $C82; to retrace 1 314 666; `idle` true; `cpu.executed` 33 004; `idleInstructions` 506 616 |
| 41 | `advance(−5)`; `run(1000)` | 0; 0 and `idleInstructions` 507 616 |
| 42 | `reset()` | CSR0 $2; `idle` false; to retrace still 1 314 666 |
| 43 | `Dimension(rom: Data(), screen: .hd)` | `vramBytes` 8 388 608, `rowPixels` 1920, `advance(0)` = 0, to retrace 1 000 000 |
| 44 | `DimensionBoard(rom: Data(), banks: [8, 0, 0, 0])` | traps |
| 45 | package test `dimensionMemoryTrafficIsStable` | checksums 8 796 094 336 000 (all banks 16) and 6 597 070 819 840 ([4,0,16,4]) |

| 46 | `address(forHost:)` of $20000000, $28001000, $2FFFFFFF, $F2000000, $F2FFFFE8; of $02000000, $30000000, $F0FFFFE8, $F3000000 | $F0000000, $F8001000, $FFFFFFFF, $FF000000, $FFFFFFE8; nil each |
| 47 | `isRegister` $FEFFFFFF, $FF000000; `isSlotChip` $FFFFFFE7, $FFFFFFE8 | false, true; false, true |
| 48 | ROM of zeros: `setHostByte($5A, $F8000003)`, `hostByte($F8000003)`; `hostByte` $FFFFFFE4, $FFFFFFF0, $FFFFFFFC; `setHostByte($80, $FFFFFFEC)`, `hostByte($FFFFFFEC)`; `setHostByte(0, …)` at $FFFFFFE8, $FFFFFFF0 | true, $5A; 0, $C0, $01; true, $80; false, false |
| 49 | then `writeLong(1, $FF800010)`; `ndIRQ`, `hostByte($FFFFFFE8)` | true, $80 |
| 50 | `Dimension.fitted(rom:, hasSlots: false)`; `fitted(rom:, screen: .hd, hasSlots: true)` | throws `noSlot`; a board with `screen` hd, CSR0 $2 |
| 51 | `Dimension` as in 35, new `DimensionPace`: `isDue(at:)` 31, 32; `catchUp(to: 0, 3, 25)`; `catchUp(to: 100, 3, 25)`, `syncedAt`, to retrace; `catchUp(to: 50, 3, 25)` | false, true; nil; 0, 100, 988 000; nil (syncedAt still 100) |
| 52 | new board and pace: `catchUp(to: k, 3, 33)` for k = 1…11 | to retrace 999 000 (the carry makes eleven steps 1000 ns) |
| 53 | new board and pace: `passedOver(400)`, `catchUp(to: 1000, 3, 25)`; then catch up every 1000 until `board.idle`; `passedOver(300)`, `passedOver(200)`, catch up 1000 further; and again | 0; …; 500; 0 |
| 54 | new board: `batchCap(nil, idle: true, 3, 25)`, `batchCap(board, idle: false, 3, 25)`, `batchCap(board, idle: true, 3, 25)`; after `advance(990_000)` the last again | 512, 512, 8333; 512 |
| 55 | ROM of zeros with reset code [st.c r0,dirbase = $38400000], screen hd, new pace: `catchUp(to: 100·k, 3, 25)` for k = 1…20 | one of them throws `screenRefused`; `kernelRefusesScreen` true; `syncedAt` < 2000. With the standard screen none throws, `syncedAt` 2000 |
| 56 | 64 bytes of $4E with `48 78 03 40 48 78 04 60 42 A7 2F 02 2F 0A` at 20: `describingScreen(.hd, inDriver:)` on the bytes in place | bytes 20–27 become `48 78 04 38 48 78 07 80`; same as the `Data` form |

| 57 | reset code `orh $F800,r0,r1`; `ld.l 0(r1),r2`; `ld.l 4(r1),r3`; `ld.b 0(r1),r4`; `ld.b 7(r1),r5`; `ld.s 2(r1),r6`; `st.l r2,8(r1)`; `st.b r4,17(r1)`; `fld.d 0(r1),f2`; `fst.d f2,24(r1)`; `br` to itself; `nop`. Before running: `writeLong($10111213, $F8000000)`, `writeLong($14151617, $F8000004)` | r2 $14151617, r3 $10111213, r4 $17, r5 $10, r6 $1415; `longRead($F800000C)` $14151617, `longRead($F8000008)` 0; `readByte($F8000016)` $17, `readByte($F8000011)` 0; f2 $14151617, f3 $10111213; `longRead` $F8000018, $F800001C = $10111213, $14151617 |
| 58 | reset code `orh $F800,r0,r1`; `or $1000,r1,r1`; `bri r1`; `st.c r0,dirbase`. Before running, `writeLong` of `orh $1234,r0,r5` at $F8001004, `or $5678,r5,r5` at $F8001000, `br` to itself at $F800100C, `nop` at $F8001008 | dirbase bit 7 clear; r5 $12345678; pc within $F8001000–$F800100F |
| 59 | the reset code of 58. Before running, `writeLong` at (E XOR 4) of the entries: E = $F8002F80 := $F8003023, E = $F8003004 := $F8001023, E = $F8003040 := $F8004003; `writeLong($CAFEF00D, $F8004004)`; and at ($F8001000 + 4i) XOR 4 the words `orh $F800,r0,r6`; `or $2001,r6,r6`; `st.c r6,dirbase`; `nop`; `orh $F801,r0,r7`; `ld.l 0(r7),r8`; `br` to itself; `nop` | dirbase $F8002001; r8 $CAFEF00D; `longRead($F8003044)` $F8004023 (A set by the processor); `longRead($F8003040)` 0 |

Vectors 35–42 and 51–55 depend on the reference `I860` package's instruction timing; 57–59 on
its instruction set only (64 instructions are enough for each).

## 7. Not modelled

The i860 itself (external); the memory controller's DMA engine (its registers only store);
VRAM and DRAM timing; the video encoder and genlock behind the IIC bus; the data path's
dithering hardware (only its memory); interrupts from the host to the card through the NBIC;
the flash's real program/erase timing and status polling; JPEG and video input options.
