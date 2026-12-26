# NeXTcube — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTBoard/NeXTcube/` (library product `NeXTcube`): what
is particular to the two monochrome 68040 CPU boards MacXT builds, the **NeXTcube** and the
**NeXTcube Turbo**: their `BoardFacts` (memory, video memory, NextBus, the registers that
identify the board) and the 2-bit gray picture their video memory holds.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: the values the machine chose for a board that is not colour, as they
stood at MacXT HEAD 7e4732b (`NeXTBus.swift`, `BusMemory.swift`, `BoardRegisters.swift`,
`BoardRegisterIO.swift` of `Packages/MacXTMachine`), and that package's `CLEANROOM_SPEC.md`
(3.2.1, 3.2.2, 3.2.7, 3.4.1, 3.4.2, 3.4.8, 3.5.2).
Manual: **none held.** The project holds no NeXT hardware manual for these boards and
nothing in this document has been checked against one. Every value is what the NeXT boot
ROMs (Rev 2.5 v66 on the NeXTcube, Rev 3.3 v74 on the Turbo), NeXTSTEP 3.3 and OPENSTEP 4.2
read back or rely on when they run on MacXT; all of Part 3 is therefore **[compat]** and
must be reproduced exactly.

Sources beside the guests (December 2026): NetBSD's next68k port (BSD licence) has where video memory lies
(`include/cpu.h`: `MONOBASE`, `TURBOFBBASE`) and the rows' distance (`dev/nextdisplay.c`: 1152 pixels, 1120 on a turbo board).

Notation: `$` = hexadecimal. "Standard screen" = 1120 × 832.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTcube` and test target `NeXTcubeTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). Depends on `NeXTBoardFacts` (same package). |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Where the values and code came from. |
| `PROVENANCE.json` | 12 | The files they were taken from and their SHA-256. |
| `Sources/NeXTcube/CubeBoard.swift` | 81 | `CubeBoard`: the two boards' facts; the gray picture. |
| `Tests/NeXTcubeTests/CubeBoardTests.swift` | 65 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

`public enum CubeBoard` (no cases)

| Member | Behaviour |
|---|---|
| `public static func facts(turbo: Bool) -> BoardFacts` | 3.1: the NeXTcube Turbo's facts when `turbo`, else the NeXTcube's. The same value every time. |
| `public static func pictureBytes(rowPixels: Int, width: Int, height: Int) -> Int` | 3.3. |
| `public static func rgba(video: [UInt8], rowPixels: Int, width: Int, height: Int) -> [UInt8]` | 3.3. |

---

## Part 3 — Detailed behaviour **[compat]**

### 3.1 The facts

| `BoardFacts` member | NeXTcube | NeXTcube Turbo | What the machine does with it |
|---|---|---|---|
| `boardName` | "NeXTcube" | "NeXTcube Turbo" | Shown in menus and reports; equals the machine type's name. |
| `color` | false | false | |
| `turbo` | false | true | Selects the turbo devices: memory controller, ADB, the turbo forms of the DMA and Ethernet registers; no BMAP. |
| `boardMHz` | 25 | 33 | The speed the guest's kernel records for the board (GuestPatches `BoardClock`). |
| `mainMemoryBytes` | 64 MiB | 128 MiB | Main memory from $04000000. |
| `memoryCode` | $FB6D | $0249 | Bytes 10 and 11 of the clock chip's RAM at Start. Measured, not **[compat]**: what each board's ROM writes to a blank chip for this memory (`Packages/MacXTChips/Clock/CLEANROOM_SPEC.md`, 5.2). |
| `videoMemoryBytes` | 256 KiB | 256 KiB | |
| `videoAddress` | $0B000000 | $0C000000 | |
| `standardRowPixels` | 1152, of which 1120 are shown | 1120 | Row pitch of the standard picture. |
| `blendsWrites` | true | false | 3.2. |
| `hasNextBusSlots` | true | true | Slot space answers; a NeXTdimension can be fitted in slot 2. |
| `chipInBoardSpace` | true | false | The interface chip's control and ID registers at $02020000. On the Turbo those addresses are bus errors; the slot registers at $F0FFFFE8 answer on both. |
| `systemControl1` | $00002002 | $00004000 | Read at $0200C000. Not **[compat]**: 3.5. |
| `scr2Reset` | $00000000 | $00000000 | Not **[compat]**: 3.5. |
| `kmsRevision` | 0 | 1 | |
| `retraceSource` | `videoDMA` | `memoryController` | |

### 3.2 What stays in the machine
On the NeXTcube, addresses $10000000–$1FFFFFFF and $0C000000–$0FFFFFFF are aliases of main
and video memory through which a write is combined with what is already there, by one of
four functions on 2-bit pixels. This module only says that the board has them
(`blendsWrites`). The address arithmetic and the four functions are in MacXTMachine
(`BusMemory`; its specification, 3.2.2), because they are on the path of the guest's
drawing and the machine is compiled as one module for that path.

### 3.3 The picture
Video memory holds 2 bits a pixel, four pixels to a byte, the most significant pair
first. Level 0 is white and level 3 black: shade = 255 − level × 85 for red, green and blue
alike.

- `pictureBytes(rowPixels, width, height)` = ⌈`BoardFacts.shownPixels`(rowPixels, width,
  height) / 4⌉: the bytes from the start of video memory to the end of the last pixel
  shown.
- `rgba(video, rowPixels, width, height)`: `width` × `height` pixels of four bytes (red,
  green, blue, 255), row after row. Pixel (x, y) is pixel number y × `rowPixels` + x of
  video memory. `rowPixels` is a multiple of 4. `video` must hold at least `pictureBytes`
  (a precondition); no byte beyond that is read. A picture with no rows or no columns is
  empty.

For the standard screen: on the NeXTcube 831 × 1152 + 1120 pixels = 239,608 bytes; on the
Turbo 1120 × 832 pixels = 232,960 bytes. Both fit the 256 KiB.

### 3.4 How the machine uses it (MacXT `MachineType`, `BusMemory`)
`MachineType.cube.facts` and `.cubeTurbo.facts` are `facts(turbo: false)` and
`facts(turbo: true)`. The machine's `rgba` and `pictureBytes` for a board that is not colour
are these functions, called with the screen's width and height and the row pitch:
`standardRowPixels` on the standard screen, the screen's width on a larger one.

---

### 3.5 The two system control registers
The fields are named by the ROMs' own monitor, and the values are what the guests were
measured to need (`Packages/MacXTMachine/CLEANROOM_SPEC.md`, 6.1 and 6.3).

- **NeXTcube, SCR1 $00002002.** "CPUrev" (bits 15:8) = $20: with $00 the system stops at an
  instruction of another processor, with the NeXTstation Color's $30 the ROM drives that
  board's registers. "ccms" (bits 1:0) = 2: the ROM prints "CPU MC68040 25 MHz" (0, 1 and 3
  give 16, 20 and 33). The other fields ("sid", "DMArev", "vmss", "mmss") are 0: nothing a
  guest shows or does changes with them (with "mmss" 0 or 1 the ROM prints "memory 100 nS").
  The earlier value, $00012052, also had DMArev 1, vmss 1 and mmss 1.
- **NeXTcube Turbo, SCR1 $00004000.** 4 in bits 15:12 is what the Rev 3.3 ROM looks for: it
  then takes the memory controller's register at $02200000 for SCR1 (machine 8, the NeXTcube
  Turbo: NeXTTurboMemoryController). Without the 4 the ROM does not start; nothing else in
  the long is needed.
- **SCR2 after a reset: 0 on both.** The Rev 2.5 ROM writes the register itself (its monitor
  then shows `00ff0880`). The NeXTcube Turbo starts the same with $00000000 as with the
  earlier $00001080; its monitor shows `00000000<DSPreset>`.

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `theNeXTcubesFacts` | Every member of `facts(turbo: false)`. |
| `theNeXTcubeTurbosFacts` | Every member of `facts(turbo: true)`; it differs from the other. |
| `videoMemoryHoldsTheStandardPicture` | The two standard picture sizes of 3.3 and that they fit; a width that is not a multiple of four; no rows. |
| `twoBitsAPixelMostSignificantFirstAndZeroIsWhite` | A 6 × 2 picture in rows 8 apart: the four shades in order; bytes behind the picture are not read; an empty picture. |
| `everyByteValueConvertsAsFourPixels` | All 256 byte values. |

Through a machine: MacXTMachine's `BoardFactsTests` (each fact as the guest finds it on the
bus), `DisplayConversionTests`, and the application's `MacXTTests`, `NBICTests`,
`TurboBoardTests`, `MemoryWriteFunctionTests`.

## Part 5 — Not modelled
The 68030 NeXT Computer and NeXTcube (MacXT builds 68040 boards only), memory sizes other
than the two given, the monochrome NeXTstation boards, and the fields of system control
register 1 that no guest shows or needs (3.5).
