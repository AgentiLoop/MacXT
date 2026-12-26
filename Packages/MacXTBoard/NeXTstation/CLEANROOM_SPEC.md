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
colour registers reach is Brooktree's Bt463, modelled from NetBSD's `bt463reg.h` and the guests' logged accesses (no data sheet is held) in the
`Bt463RAMDAC` module of MacXTChips; this module only says where it answers.

Sources beside the guests (December 2026): NetBSD's next68k port (BSD licence) has where video memory lies
(`include/cpu.h`: `COLORBASE`, `TURBOFBBASE`) and the rows' distance (`dev/nextdisplay.c`: 1152 pixels, 1120 on a turbo board).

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
| `Tests/NeXTstationTests/StationBoardTests.swift` | 73 | Swift Testing; see Part 4. |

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
| `standardRowPixels` | 1152, of which 1120 are shown | 1120 | Row pitch of the standard picture. |
| `blendsWrites` | false | false | No memory-write-function aliases. |
| `hasNextBusSlots` | false | false | No slot space and no NeXTdimension: outside $02000000–$0201FFFF every device address is a bus error. |
| `chipInBoardSpace` | false | false | No NextBus interface chip. |
| `systemControl1` | $00003002 | $00004000 | Read at $0200C000. Not **[compat]**: 3.5. |
| `scr2Reset` | $00000000 | $00001000 | Not **[compat]**: 3.5. |
| `kmsRevision` | 0 | 1 | |
| `retraceSource` | `colorVideo` | `memoryController` | |

### 3.2 The colour registers: `colorRegister(at: address, turbo:)`
`address` is a device address (after the machine's mirror fold).

**Turbo Color.** $0201C000–$0201C003 are the Bt463's four registers: `dac(address AND 3)`.
Anything else: nil. There are no video bytes. [measured: the Rev 3.3 ROM and both kernels
write these four addresses and no other of the block; MacXTMachine 6.2]

**Color.** NetBSD's seven addresses (next68k `cpu.h`: `NEXT_P_C16_DAC_0` … `_3`,
`NEXT_P_C16_CMD_REG`, `NEXT_P_DRAM_TIMING`, `NEXT_P_VRAM_TIMING`; "All COLOR_FB registers are
1 byte wide"):

| Address | Register |
|---|---|
| $02018100–$02018103 | `dac(address AND 3)` |
| $02018180 | `videoByte(0)`: the video command |
| $02018190 | `videoByte(1)`: the memory controller's DRAM timing |
| $02018198 | `videoByte(2)`: its VRAM timing |
| anything else | nil |

The guests use these addresses and no repeat of them [measured, MacXTMachine 6.2]; the
earlier code answered every 512 bytes through the 8 KiB block.

What the registers do is not this module's: the Bt463's four registers are `Bt463RAMDAC`'s;
the three bytes are stored by the machine, and the video command byte also
enables and clears the retrace interrupt, by NeXT's `C16_CMD_INTRENA` and `C16_CMD_CLRINTR`
(MacXTMachine's specification, 3.4.8, 3.5.3 and 6.1). On the Color board the serial controller's five bytes are in the same 8 KiB window
(offsets 0 to 4; NeXTSerial 3.1); the two do not overlap, and the machine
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

### 3.5 The two system control registers
The fields are named by the ROMs' own monitor, and the values are what the guests were
measured to need (`Packages/MacXTMachine/CLEANROOM_SPEC.md`, 6.1 and 6.3).

- **NeXTstation Color, SCR1 $00003002.** "CPUrev" (bits 15:8) = $30: with the NeXTcube's $20
  the ROM drives that board's devices and the machine halts. "ccms" (bits 1:0) = 2: the ROM
  prints "CPU MC68040 25 MHz". The other fields are 0; OPENSTEP starts the same with
  "DMArev" 0 as with the earlier value's 1 ($00013052).
- **NeXTstation Turbo Color, SCR1 $00004000**, as on the NeXTcube Turbo: 4 in bits 15:12
  sends the Rev 3.3 ROM to the memory controller's register (machine 5 there). The earlier
  value had $F in the top four bits ("sid") as well; both systems start the same without
  it, and on the NeXTcube Turbo an $F there halts the machine.
- **SCR2 after a reset.** Color: 0; the ROM writes it (its monitor then shows `00000880`).
  Turbo Color: $00001000, the ROM's "vmode" (bit 12): with it clear neither system starts.
  The earlier value also had bit 7 ("local"), which nothing needs.

---

## Part 4 — Test file

| Test | Behaviour pinned |
|---|---|
| `theNeXTstationColorsFacts` | Every member of `facts(turbo: false)`. |
| `theNeXTstationTurboColorsFacts` | Every member of `facts(turbo: true)`; it differs from the other. |
| `colourRegistersOfTheNonTurboBoard` | The four RAMDAC addresses and the three video bytes; eleven addresses that are no register, among them two that were repeats. |
| `colourRegistersOfTheTurboBoardAreTheRAMDACAlone` | The four addresses; eight that are no register, among them the rest of the block and the Color board's. |
| `videoMemoryHoldsTheStandardPicture` | The two standard picture sizes of 3.3 and that they fit; no rows. |
| `twelveBitColourInBigEndianWordsEachLevelTimesSeventeen` | A 3 × 2 picture in rows 4 apart: primaries, white, mixed levels, the unused low bits; bytes behind the picture are not read; an empty picture. |

Through a machine: MacXTMachine's `BoardFactsTests` (each fact as the guest finds it on the
bus) and `ColorConversionTests` (all 65,536 pixel words), and the application's
`ColorStationTests` and `TurboBoardTests`.

## Part 5 — Not modelled
The monochrome NeXTstation and NeXTstation Turbo (MacXT builds the colour boards only),
memory sizes other than the two given, what the DRAM and VRAM timing bytes do, and the
meaning of the individual bits of system control register 1.
