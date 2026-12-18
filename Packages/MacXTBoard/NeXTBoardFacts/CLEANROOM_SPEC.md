# NeXTBoardFacts — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTBoard/NeXTBoardFacts/` (library product
`NeXTBoardFacts`): the type `BoardFacts`, one value that says what differs between the NeXT
CPU boards MacXT builds. The values are not here: the `NeXTcube` module gives those of the
NeXTcube and NeXTcube Turbo, the `NeXTstation` module those of the NeXTstation Color and
NeXTstation Turbo Color. The machine (`MacXTMachine`) reads one `BoardFacts` when it is made.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: the places where the machine told its boards apart by two flags, colour
and turbo, as they stood at MacXT HEAD 7e4732b (`NeXTBus.swift`, `BusMemory.swift`,
`BoardRegisters.swift`, `BoardRegisterIO.swift` of `Packages/MacXTMachine`), and that
package's `CLEANROOM_SPEC.md` (3.2.1, 3.2.2, 3.2.7, 3.4.1, 3.4.2, 3.4.8, 3.5.1, 3.5.2).
Manual: none. The type is MacXT's own way of holding these facts and corresponds to no
hardware. Where a board's values come from is said with the values, in the two board
modules' specifications.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTBoardFacts` and test target `NeXTBoardFactsTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). No dependencies. |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Where the type came from. |
| `PROVENANCE.json` | 12 | The files whose branches on colour and turbo it replaces, and their SHA-256. |
| `Sources/NeXTBoardFacts/BoardFacts.swift` | 91 | The `BoardFacts` value type. |
| `Tests/NeXTBoardFactsTests/BoardFactsTests.swift` | 31 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

`public struct BoardFacts: Equatable, Sendable`, every member a `public let`, set by one
memberwise `public init` whose parameters are the members in the order below, with the same
labels and no defaults.

| Member | Type | Meaning |
|---|---|---|
| `boardName` | `String` | The board as the menus show it. |
| `color` | `Bool` | 12-bit colour video in 16-bit pixels, instead of 2-bit gray. |
| `turbo` | `Bool` | A turbo board. |
| `boardMHz` | `Int` | The clock of the real board's 68040. |
| `mainMemoryBytes` | `Int` | Main memory the machine is built with. |
| `videoMemoryBytes` | `Int` | Video memory for the standard 1120 × 832 screen. |
| `videoAddress` | `UInt32` | Where video memory answers. |
| `videoWindowBytes` | `UInt32?` | How many bytes from `videoAddress` answer as video memory; nil = exactly the video memory. In a longer window the memory repeats. |
| `standardRowPixels` | `Int` | Pixels from one row of video memory to the next on the standard screen. |
| `blendsWrites` | `Bool` | The memory-write-function aliases exist (MacXTMachine 3.2.2). |
| `hasNextBusSlots` | `Bool` | NextBus slot space answers and a NeXTdimension can be fitted. |
| `chipInBoardSpace` | `Bool` | The NextBus interface chip's control and ID registers answer at $02020000 (NeXTInterfaceChip 3.3). |
| `systemControl1` | `UInt32` | What system control register 1 ($0200C000) reads. |
| `scr2Reset` | `UInt32` | System control register 2 after a reset; its four bytes, most significant first. |
| `forcedMaskBits` | `UInt32` | Bits of the interrupt mask that are always set in the stored mask and read back as 0. |
| `floppyRegister3`, `floppyRegister6` | `UInt8` | What registers 3 and 6 of the floppy controller's block read on this board. |
| `kmsRevision` | `UInt8` | The revision the keyboard, mouse and sound chip reports. |
| `retraceSource` | `RetraceSource` | What paces the 68 Hz vertical retrace interrupt (MacXTMachine 3.4.8). |

`public enum BoardFacts.RetraceSource: Equatable, Sendable` — `videoDMA` (the video channel
of the DMA chip), `memoryController` (the turbo memory controller), `colorVideo` (the colour
board's video command byte, armed for one interrupt at a time).

`public static func shownPixels(rowPixels: Int, width: Int, height: Int) -> Int` — 3.2.

---

## Part 3 — Detailed behaviour

### 3.1 A value and nothing more
`BoardFacts` stores what it is given and checks nothing. Two are equal when every member is.
It has no behaviour that depends on the members; what each one causes is the machine's
(the sections of MacXTMachine's specification named in Part 2).

### 3.2 shownPixels
Pixels from the start of video memory to the end of the last pixel shown, for a picture
`width` × `height` whose rows lie `rowPixels` apart: (`height` − 1) × `rowPixels` + `width`
when `height` > 0, else 0. The last row is not padded to `rowPixels`. Both board modules
size their pictures with it.

### 3.3 How the machine uses it (MacXT `MachineType`, `NeXTBus`, `BoardRegisters`)
`MachineType.facts` is `StationBoard.facts(turbo:)` for the two colour boards and
`CubeBoard.facts(turbo:)` for the two cubes. A bus and its board registers read it once
when they are made and keep what they need: the two flags as flags, because the register
decode asks them on every access; the rest in the stored value. Nothing on the path of an
emulated instruction calls into this module or into the board modules.

---

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `factsKeepWhatTheyAreGivenAndCompareByValue` | Every member reads back; equality by value; a different retrace source or window makes a different value. |
| `shownPixelsEndAtTheLastPixelOfTheLastRow` | 1152-pixel rows with 1120 shown; rows as wide as the picture; one row; no rows. |

That the machine is built from the facts is pinned in MacXTMachine's `BoardFactsTests`.

## Part 5 — Not here
Anything a board has that the others have in the same way (the device registers of
$02000000–$0201FFFF, their behaviour, the 68040), and MacXT's own speed-up of the board
clock (50 and 66 MHz; MacXTMachine's specification, Status item 1).
