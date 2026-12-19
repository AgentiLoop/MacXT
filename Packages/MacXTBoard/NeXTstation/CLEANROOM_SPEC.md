# NeXTstation — Clean-Room Behavioural Specification

Subject: the module at `Packages/MacXTBoard/NeXTstation/` (library product `NeXTstation`):
what is particular to the two colour 68040 CPU boards MacXT builds, the **NeXTstation
Color** and the **NeXTstation Turbo Color**: their `BoardFacts` (memory, video memory, the
registers that identify the board), where their colour registers answer, and the 12-bit
colour picture their video memory holds.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Scope of evidence: the values the machine chose for a colour board, as they stood at MacXT
HEAD 7e4732b (`NeXTBus.swift`, `BusMemory.swift`, `BoardRegisters.swift`,
`BoardRegisterIO.swift` of `Packages/MacXTMachine`), and that package's `CLEANROOM_SPEC.md`
(3.2.1, 3.2.2, 3.2.7, 3.4.1, 3.4.2, 3.4.8, 3.5.1, 3.5.2).
Manual: **none held** for the boards. The project holds no NeXT hardware manual for them,
and its own development notes say of the colour board "Not verified against NeXT hardware
documentation" (`DEVELOPMENT_DETAILS.md`). Every value and address is what the NeXT boot ROMs
(Rev 2.5 v66 on the NeXTstation Color, Rev 3.3 v74 on the Turbo Color), NeXTSTEP 3.3 and
OPENSTEP 4.2 read back or rely on when they run on MacXT; all of Part 3 is therefore
**[compat]** and must be reproduced exactly. One part is a manufacturer's: the RAMDAC the
colour registers reach is Brooktree's Bt463, modelled from its data sheet in the
`Bt463RAMDAC` module of MacXTChips; this module only says where it answers.

Notation: `$` = hexadecimal. "Standard screen" = 1120 × 832.

---

## Part 1 — File inventory

| File | Lines | Responsibility |
|---|---|---|
| `Package.swift` | — | No manifest of its own: target and library product `NeXTstation` and test target `NeXTstationTests` of `Packages/MacXTBoard/Package.swift` (tools 6.0, macOS 14+). Depends on `NeXTBoardFacts` (same package). |
| `LICENSE` | 21 | MIT licence. |
| `NOTICE.md` | 3 | Where the values and code came from. |
| `PROVENANCE.json` | 12 | The files they were taken from and their SHA-256. |
| `Sources/NeXTstation/StationBoard.swift` | 95 | `StationBoard`: the two boards' facts; the colour register decode; the colour picture. |
| `Tests/NeXTstationTests/StationBoardTests.swift` | 74 | Swift Testing; see Part 4. |

---

## Part 2 — Public interface (must match exactly)

`public enum StationBoard` (no cases)

| Member | Behaviour |
|---|---|
| `public static func facts(turbo: Bool) -> BoardFacts` | 3.1: the Turbo Color's facts when `turbo`, else the Color's. The same value every time. |
| `public enum ColorRegister: Equatable, Sendable` | `dac(UInt32)`: one of the Bt463's four registers, 0–3. `videoByte(Int)`: one of three bytes, 0 the video command, 1 the DRAM timing byte, 2 the VRAM timing byte. |
| `public static func colorRegister(at address: UInt32, turbo: Bool) -> ColorRegister?` | 3.2. Usable from inlined code in other modules. |
| `public static func pictureBytes(rowPixels: Int, width: Int, height: Int) -> Int` | 3.3. |
| `public static func rgba(video: [UInt8], rowPixels: Int, width: Int, height: Int) -> [UInt8]` | 3.3. |

---

## Part 3 — Detailed behaviour **[compat]**

### 3.1 The facts

| `BoardFacts` member | NeXTstation Color | NeXTstation Turbo Color | What the machine does with it |
|---|---|---|---|
| `boardName` | "NeXTstation Color" | "NeXTstation Turbo Color" | Shown in menus and reports; equals the machine type's name. |
| `color` | true | true | The colour registers of 3.2 exist; the picture is 3.3's. |
| `turbo` | false | true | Selects the turbo devices: memory controller, ADB, the turbo forms of the DMA and Ethernet registers; no BMAP. |
| `boardMHz` | 25 | 33 | The speed the guest's kernel records for the board (GuestPatches `BoardClock`). |
| `mainMemoryBytes` | 32 MiB | 128 MiB | Main memory from $04000000. |
| `memoryCode` | $F249 | $0249 | Bytes 10 and 11 of the clock chip's RAM at Start. Measured, not **[compat]**: what each board's ROM writes to a blank chip for this memory (`Packages/MacXTChips/Clock/CLEANROOM_SPEC.md`, 5.2). |
| `videoMemoryBytes` | 2 MiB | 2 MiB | |
| `videoAddress` | $2C000000 | $0C000000 | |
| `videoWindowBytes` | $01000000 | $01000000 | 16 MiB: the memory repeats. |
| `standardRowPixels` | 1152, of which 1120 are shown | 1120 | Row pitch of the standard picture. |
| `blendsWrites` | false | false | No memory-write-function aliases. |
| `hasNextBusSlots` | false | false | No slot space and no NeXTdimension: outside $02000000–$0201FFFF every device address is a bus error. |
| `chipInBoardSpace` | false | false | No NextBus interface chip. |
| `systemControl1` | $00013052 | $F0004000 | Read at $0200C000. On the Turbo Color $0200C800 reads the same value; on the Color it reads 0. |
| `scr2Reset` | $00000000 | $00001080 | |
| `floppyRegister3`, `floppyRegister6` | $03, $41 | $03, $C0 | Read at $02014103 and $02014106, with or without a floppy drive. |
| `kmsRevision` | 0 | 1 | |
| `retraceSource` | `colorVideo` | `memoryController` | |

### 3.2 The colour registers: `colorRegister(at: address, turbo:)`
`address` is a device address (after the machine's mirror fold).

**Turbo Color.** Every address in $0201C000–$0201DFFF is a Bt463 register: `dac(address AND
3)`. Anything else: nil. There are no video bytes.

**Color.** Outside $02018000–$02019FFF: nil. Inside, let d = (address − $02000000) AND
$1E1FF (address bits 9 to 12 are not decoded, so what follows repeats every 512 bytes
through the window):

| d | Register |
|---|---|
| $18100–$18103 | `dac(address AND 3)` |
| $18180 | `videoByte(0)`: the video command |
| $18190 | `videoByte(1)`: DRAM timing |
| $18198 | `videoByte(2)`: VRAM timing |
| anything else | nil |

What the registers do is not this module's: the Bt463's four registers are `Bt463RAMDAC`'s;
the three bytes are stored and read back by the machine, and the video command byte also
arms and acknowledges the retrace interrupt (MacXTMachine's specification, 3.4.8 and
3.5.3). On the Color board the serial controller's eight bytes are in the same 8 KiB window
(offsets below 8 of every 512; NeXTSerial 3.1); the two do not overlap, and the machine
asks for a colour register first.

### 3.3 The picture
Video memory holds 16 bits a pixel, big-endian: four bits of red, four of green, four of
blue, and four that are not colour (RRRRGGGG BBBBxxxx). Each 4-bit level becomes level ×
17, so 0 → 0 and 15 → 255.

- `pictureBytes(rowPixels, width, height)` = `BoardFacts.shownPixels`(rowPixels, width,
  height) × 2: the bytes from the start of video memory to the end of the last pixel
  shown.
- `rgba(video, rowPixels, width, height)`: `width` × `height` pixels of four bytes (red,
  green, blue, 255), row after row. Pixel (x, y) is pixel number y × `rowPixels` + x of
  video memory. `video` must hold at least `pictureBytes` (a precondition); no byte beyond
  that is read. A picture with no rows or no columns is empty.

For the standard screen: on the Color (831 × 1152 + 1120) × 2 = 1,916,864 bytes; on the
Turbo Color 1120 × 832 × 2 = 1,863,680 bytes. Both fit the 2 MiB.

### 3.4 How the machine uses it (MacXT `MachineType`, `BoardRegisterIO`, `BusMemory`)
`MachineType.colorStation.facts` and `.colorStationTurbo.facts` are `facts(turbo: false)`
and `facts(turbo: true)`. On a colour board the register decode asks `colorRegister` for
every device address that the floppy block, the DSP port, the printer, the SCSI and Ethernet
controllers, the event counter, the hardclock, the optical controller and (on a turbo
board) the ADB and memory controller have not claimed. The machine's `rgba` and
`pictureBytes` for a colour board are these functions, called with the screen's width and
height and the row pitch: `standardRowPixels` on the standard screen, the screen's width on
a larger one.

---

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `theNeXTstationColorsFacts` | Every member of `facts(turbo: false)`. |
| `theNeXTstationTurboColorsFacts` | Every member of `facts(turbo: true)`; it differs from the other. |
| `colourRegistersOfTheNonTurboBoard` | The four RAMDAC addresses and the three video bytes; their repetition through the window; nine addresses that are no register. |
| `colourRegistersOfTheTurboBoardAreTheRAMDACAlone` | Six addresses of the window by their low two bits; five addresses outside it, among them the Color board's. |
| `videoMemoryHoldsTheStandardPicture` | The two standard picture sizes of 3.3 and that they fit; no rows. |
| `twelveBitColourInBigEndianWordsEachLevelTimesSeventeen` | A 3 × 2 picture in rows 4 apart: primaries, white, mixed levels, the unused low bits; bytes behind the picture are not read; an empty picture. |

Through a machine: MacXTMachine's `BoardFactsTests` (each fact as the guest finds it on the
bus) and `ColorConversionTests` (all 65,536 pixel words), and the application's
`ColorStationTests` and `TurboBoardTests`.

## Part 5 — Not modelled
The monochrome NeXTstation and NeXTstation Turbo (MacXT builds the colour boards only),
memory sizes other than the two given, what the DRAM and VRAM timing bytes do, and the
meaning of the individual bits of system control register 1.
