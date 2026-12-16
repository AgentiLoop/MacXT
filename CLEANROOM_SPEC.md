# MacXT application (`Sources/MacXT`) — Clean-Room Behavioural Specification

Subject: the executable target `MacXT` of the root `Package.swift`: the emulated NeXT
68040 machine that ties the device packages together (bus, board registers, device time,
run loop, screen-size patches, DSP board glue, guest information services), and the macOS
application around it (session, setup, display, menus).
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Status: complete. Part A = machine core (Parts 2–4), Part B = application layer
(Parts 5–8), Part 9 = test-suite survey.

Scope of evidence: derived by reading all 20 source files listed below and the 57 tracked test files
(MacXT HEAD 4bc92e2). Re-verified 2026-12-11 against HEAD 1f53b49: `Sources/MacXT` and
`Package.swift` are unchanged since 4bc92e2 and every line count in Part 1 still matches; the
22 device packages have since been rewritten from their own clean-room specs (originals kept
beside them as `Packages/<Name>_org`, not referenced by `Package.swift`) with the interfaces
this document relies on unchanged. Every device module used has its own `Packages/<Parent>/<Name>/CLEANROOM_SPEC.md` (the five parent packages and what each module depends on are in `Packages/README.md`); the
68040 core is `../M68K`, the i860 `../I860`, the DSP56001 `../DSP`, each with its own
specification. Register addresses come from NetBSD `sys/arch/next68k/include/cpu.h` as the
source states; register *behaviour* not documented there was fitted to what the NeXT ROMs,
NeXTSTEP 3.3 and OPENSTEP 4.2 read back, and is marked **[compat]**. Guest-binary byte
patterns that the emulator searches for and patches are facts about third-party binaries
and are reproduced exactly.

Notation: `$` = hexadecimal; all guest memory is big-endian; "device address" = the address
after the BMAP mirror fold (3.2.2). "Throws bus error" = the access raises a guest bus error
(`NeXTBusError`, which the 68040 core turns into an access-fault exception). "Halts" = a
host-side `MachineError` that stops the emulation.

---
## Boot-mode addendum — preserve in Clean Room I and II

This additive contract supplements the historical baseline below. It covers the current
boot-mode integration in `Packages/MacXTCore/Sources/MacXTCore/`; the source references
record extraction evidence, not instructions for a clean-room implementer to read code.
The Clock module's `CLEANROOM_SPEC.md` contains the Clean Room I RTC contract, and its
`CLEANROOM_II.md` section 8 independently includes the complete RTC and application contract
so a Clean Room II rewrite does not depend on this Clean Room I document.

### User-visible behavior and lifecycle

The focused window's top-level `Boot` menu offers an inline `Boot Mode` picker with
`Verbose` (true) and `Graphical` (false), and the notice
`Applies on Next Start (Not Reset)`. With no focused session the picker is disabled and
its fallback value is true. Evidence: `Packages/MacXTCore/Sources/MacXTCore/MacXTApp.swift:209–218,281–289`.

`EmulatorSession.verboseBoot` is a published Boolean initially true. Changing it invokes
normal setup persistence, not a mutation of the existing machine. New-machine construction
sets `machine.bus.verboseBoot` before the emulator starts; session Reset only forwards a
reset request, without rebuilding or applying a newly selected preference. Thus changing
Boot Mode requires Start, not Reset; a machine reset retains its existing RTC selection.
Evidence: `Packages/MacXTCore/Sources/MacXTCore/EmulatorSession.swift:120,530–545,574–581,627`;
`Tests/MacXTTests/BootModeTests.swift:56–66`.

### Persistence compatibility

`MachineSetup.verboseBoot: Bool?` defaults to nil and uses Codable key `verboseBoot`.
Session setup export records nil for verbose and false for graphical. Restoration uses
`newValue.verboseBoot ?? true`: missing/nil legacy values remain verbose, explicit false
is graphical, and explicit true is verbose. Preserve the property name, type and key.
Evidence: `Packages/MacXTCore/Sources/MacXTCore/MachineSetup.swift:42–67`;
`Packages/MacXTCore/Sources/MacXTCore/EmulatorSession.swift:285–327`.

The setting participates in `LastMachine` and named `Machines` through the existing setup
record. A remembering session restores its last setup; saving a named machine captures
its setup, and selecting it restores that setup. The existing remember guards still apply:
persistence enabled, not restoring, and any required SSD pair valid. Scripted sessions do
not restore/save the last setup through this mechanism.
Evidence: `Packages/MacXTCore/Sources/MacXTCore/MachineSetup.swift:148–155,203–217`;
`Packages/MacXTCore/Sources/MacXTCore/EmulatorSession.swift:33–38,200–224,338–342`.

### Bus and RTC contract

`NeXTBus.verboseBoot: Bool` directly forwards reads and writes to `board.rtc.verboseBoot`.
The public RTC property reads bit $08 of NVRAM byte 14 (address $0E); setting it modifies
only that bit and repairs checksum bytes 30/31, preserving every other payload bit/byte.
Checksum: sum fifteen big-endian words from bytes 0–29, repeatedly fold end-around carries,
complement the 16-bit result, store high byte then low byte. Repair happens even on a
same-value assignment. The folded sum including checksum must be $FFFF.
Evidence: `Packages/MacXTCore/Sources/MacXTCore/NeXTBus.swift:221–224`;
`Packages/MacXTChips/Clock/Sources/MC68HC68T1Clock/RTCSerial.swift:42–56`.

ROM-backed construction starts byte 14 at $0B (verbose); graphical changes it to $03 if
other bits are unchanged. No-ROM construction retains zero RAM (getter false). RTC reset
and interface reset preserve RAM; guest serial RAM writes remain raw stores without host
checksum repair. Never implement the setting by recreating all NVRAM or by changing
unrelated clock/timing behavior.
Evidence: `Packages/MacXTChips/Clock/Sources/MC68HC68T1Clock/RTCSerial.swift:15,29–56,125–135,150–163`.

### Regression acceptance

Preserve the existing `Tests/MacXTTests/BootModeTests.swift` unchanged. Run the root test
target filtered to `bootMode`; Clock package-only tests do not cover application integration.

1. Lines 8–34: all machine types, ROM-backed initial verbose, false/true/false transitions
   with reset, serially observed byte 14 = $03/$0B/$03, other payload bytes unchanged,
   and folded checksum $FFFF.
2. Lines 36–55: fresh-session verbose default, graphical last-session and named-machine
   restoration, and legacy nil setup restoring verbose.
3. Lines 57–67: both selections survive `NeXTMachine.reset()` on every machine type.
4. Lines 69–109: opt-in real boots for both selections. Enable with `MACXT_BOOT_MODE_HD`
   and also supply `MACXT_BOOT_MODE_ROM`. The test copies the disk to temporary storage,
   uses a 68040 with writable SCSI target 0 and floppy enabled, sets normal-speed ROM boot,
   and runs ten-million-instruction slices with idle skipping. OCR must find `File Viewer`
   within 240 seconds and two billion instructions. Presence of `MACXT_BOOT_MODE_TURBO`
   selects monochrome Turbo; `MACXT_BOOT_MODE_WIDE` selects 1920×1080.
   `MACXT_BOOT_MODE_SSD` supplies an optional PV disk copied to temporary storage. The SCSI
   clock uses host time; a user network is attached at speed 1000 and stopped on exit.
   Skipping this test is not boot evidence.

---

## Part 1 — File inventory

| File | Lines | Part | Responsibility |
|---|---|---|---|
| `Package.swift` (root) | — | — | Tools 6.0, macOS 14+, executable `MacXT`, test target `MacXTTests`. Depends on the five parent packages `Packages/MacXTHost`, `MacXTChips`, `MacXTBoard`, `MacXTDimension`, `MacXTServices` (23 library products, including `EmulatorMediaHost`) plus `../M68K`, `../I860`, `../DSP`. Built with `-enforce-exclusivity=unchecked`. |
| `Processor.swift` | 42 | A | `CPUModel` (only 68040 selectable) and `Processor`, a thin wrapper over the M68K library's `MC68040`. |
| `MachineTypes.swift` | 58 | A | `MachineSpeed` (1×/2×/4×), `MachineType` (four boards), `NeXTBusError`, `MachineError` and its messages. |
| `SCC.swift` | 56 | A | NeXT address decode, clock byte and interrupt routing around the Z8530 package. |
| `BusMemory.swift` | 143 | A | Static helpers: undecoded window, BMAP mirror fold, NextBus slot register decode, memory-write-function aliases and truth tables, absent-space rule, video → RGBA. |
| `NeXTBus.swift` | 512 | A | `NeXTBus` (conforms to `M68KBus`): ROM/RAM/video maps, NBIC, NeXTdimension slot, device dispatch, device-time exactness, timing constants, host-facing accessors. |
| `BusTiming.swift` | 90 | A | Device time per instruction: SCSI bursts, microsecond ticks, Ethernet passes, quiet-time fast-forward. |
| `BoardRegisters.swift` | 475 | A | Board state: every on-board device, interrupt status/mask and level encoder, SCR1/SCR2, BMAP, event counter, retrace, device-time hooks, reset. |
| `BoardRegisterIO.swift` | 398 | A | Byte read/write decode of the board register space, including the drive-less floppy controller subset. |
| `DSPBoard.swift` | 206 | A | Board side of the DSP56001: host port, SCR2 DSP bits, memory switch, DMA byte movement, CPU interrupt routing. |
| `NeXTMachine.swift` | 449 | A | `NeXTMachine`: CPU + bus, input queueing and mouse acceleration compensation, media changes, batched run loop with idle-loop skipping, NeXTdimension sync, shutdown detection. |
| `ScreenSize.swift` | 314 | A | `NeXTBus` extension: larger-screen video memory size, ROM display-description patch with CRC fix, early-globals move, kernel patches. |
| `SystemInfo.swift` | 187 | A | Guest services on gateway ports 3334/3335: system report, clipboard copy, uptime, isolated speed benchmark. |
| `Emulator.swift` | 316 | B | `Emulator`: the emulation thread; pacing (real speed / unpaced), input and media queues, "finished drawing" picture publication, guest-ejection counting. |
| `EmulatorSession.swift` | 512 | B | `EmulatorSession`: the window's observable model: setup, command-line options, start/pause/reset, media insertion rules, network services, refresh (picture, notices, status log). |
| `SessionDiskActions.swift` | 120 | B | Open/save panels and alerts: new blank hard disk, bootable OPENSTEP CD copy, blank floppy, media validation, Tools disk lookup. |
| `SessionDisplayWatch.swift` | 92 | B | `SessionScreen` (Show Display) and the once-a-second display watch that logs lost frames and a frozen picture. |
| `MacXTApp.swift` | 317 | B | `@main` entry (`--cpu`, `--web-host`, `--probe-rom` CLI), SwiftUI app, menus (Machine, Disk, Debug, Window sizes), toolbar. |
| `MachineSetup.swift` | 339 | B | `ROMKind`, `MachineSetup`, `SavedMachine`, `MachinePreset`, `MachineStore` (user defaults), saved-machine operations, machine menu views. |
| `MetalDisplay.swift` | 269 | B | App subclass of the EmulatorDisplay renderer, window scales, `GuestView` (keyboard map, modifiers, mouse capture), `MetalScreen`. |
| `DisplayWatchdog.swift` | 91 | B | `DiagnosticLog` (per-process log file and `sample` captures) and `MainThreadWatch` (main-thread hang detector). |
| `Tests/MacXTTests/*.swift` | 57 tracked files, 10,147 lines (61 / 11,042 with four untracked local ZZ diagnostics) | — | Surveyed in Part 9. |

---

## Part 2 — Types and interfaces (Part A; module-internal, names must match for the tests)

### 2.1 `Processor.swift`
- `enum CPUModel: String, CaseIterable, Identifiable` — cases m68000 "68000", m68020
  "68020", m68030 "68030", m68040 "68040" (kept so saved setups decode); `allCases` =
  [m68040] only; `id` = raw value.
- `struct Processor` — `var m68040: MC68040`; `init(_ model:)` (precondition: 68040,
  message "MacXT supports only the 68040."); `programCounter`; `registerSnapshot` = (D0–D7,
  A0–A7, SR); `isStopped`; `reset(memory:)`, `step(memory:) -> UInt32` (returns the new PC,
  discardable), `run(memory:instructions:executed:)`, `interrupt(level:memory:)` — each
  forwards to the 68040 core with the `NeXTBus` as its bus.

### 2.2 `MachineTypes.swift`
- `enum MachineSpeed: Int` — normal 1, double 2, quadruple 4;
  `deviceClocksPerInstruction` = 4 / raw value (4, 2, 1).
- `enum MachineType: String` — cube "NeXTcube", colorStation "NeXTstation Color",
  cubeTurbo "NeXTcube Turbo", colorStationTurbo "NeXTstation Turbo Color"; `isColor`,
  `isTurbo`; `init(color:turbo:)`.
- `struct NeXTBusError: M68KAccessFault, Equatable` — `address`, `write`; fault address
  and direction for the core.
- `enum MachineError: Error, CustomStringConvertible` with exact messages:

| Case | Description |
|---|---|
| `invalidROM(n)` | "Expected a 64 or 128 KiB ROM; received n bytes." |
| `needs68040` | "MacXT supports only 68040 machines." |
| `screenUnsupported` | "Another screen size needs a 68040 and a ROM that describes the screen as Rev 2.5 v66 and Rev 3.3 v74 do." |
| `needsCube` | "A NeXTdimension board needs a NeXTcube with a 68040." |
| `dimensionScreenUnsupported` | "The NeXTdimension board's software is not NeXTSTEP 3.3's: another screen size cannot be given to it." |
| `unmapped(a, write:)` | "Unimplemented read at $AAAAAAAA" / "Unimplemented write at $AAAAAAAA" (8 uppercase hex digits) |
| `readOnly(a)` | "ROM write at $AAAAAAAA" |

### 2.3 Other Part A types
`NeXTBus` (3.2), `BusTiming` (3.3), `BoardRegisters` (3.4), `BoardRegisterIO` (3.5),
`SCC` (3.6), `DSPBoard` (3.7), `NeXTMachine` (3.8), `NeXTBus` screen extension (3.9),
`SystemInfoReport`, `SystemInfoService`, `SystemInfoBenchmark`,
`SystemInfoClipboardService` (3.10).

---

## Part 3 — Detailed behaviour (Part A)

### 3.1 Timing constants
- Board CPU clock 25 MHz (33 MHz turbo) = `baseCPUFrequencyMHz`; the core is untimed and
  every instruction counts as 4 device clocks at 1× (`clocksPerInstruction` = 4,
  `clocksPerMicrosecond` = 25). **[compat]** (fitted to the Rev 2.5 v66 ROM's delay loop
  test, which needs delay(1000) to take 899–1100 µs).
- `cpuFrequencyMHz` = base × speed; `instructionsPerSecond` = cpuFrequencyMHz × 10^6 / 4.
- `instructions(forMicroseconds: µs, speed, turbo)` = ⌈µs × (33 or 25) /
  deviceClocksPerInstruction⌉.
- The Super Charger speeds (2×, 4×) make each instruction cost fewer device clocks; device
  clocks themselves never change.

### 3.2 NeXTBus

#### 3.2.1 Construction
`init(rom: Data, model = .m68040, machine = .cube, turbo = false, screen = .standard,
scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil, dimensionScreen = .standard,
floppyDrive = false, speed = .normal) throws`:
1. turbo := requested OR machine.isTurbo. Timing with base 33 (turbo) or 25 MHz.
2. ROM must be exactly 65,536 or 131,072 bytes, else `invalidROM(n)`. A non-68040 model is
   allowed only for a non-turbo cube, else `needs68040`.
3. With a NeXTdimension ROM: the machine must be a cube (not colour) with a 68040, else
   `needsCube`. Create `Dimension(rom:, screen: dimensionScreen)`; multiply its
   `instructionsPerMicrosecond` by the speed (the retrace clock is not scaled). If the
   dimension screen is not standard, set every SCSI target's read transform to
   `DimensionBoard.describingScreen(dimensionScreen, inDriver:)` (patches the Window Server
   driver as it is read from disk).
4. ROM image: the ROM followed by zeros to 128 KiB.
5. RAM: 128 MiB (turbo), 32 MiB (non-turbo colour), else 64 MiB, zeroed.
6. Non-standard screen requires a 68040 (`screenUnsupported`). Standard: ROM = image;
   video = 2 MiB (colour) or 256 KiB. Otherwise ROM = `describingScreen` patch (3.9) and
   video = `videoMemoryBytes(screen, color, turbo)`.
7. videoMask = video size − 1. Video window: turbo $0C000000–$0CFFFFFF; colour
   $2C000000–$2CFFFFFF; else $0B000000 + video size. Memory-write functions only on
   non-turbo monochrome. BMAP mirror on 68040 boards.
8. Board registers built with model, colour, turbo, screen, the (patched) ROM, SCSI
   targets and floppy flag.

Constants: ramBase $04000000; videoBase $0B000000; videoWidth 1120; videoHeight 832;
videoStride 288 bytes; colorVideoStride 1152 pixels. `rowPixels` = 1152 for a standard
non-turbo screen, else the screen width.

#### 3.2.2 Address helpers (`BusMemory`)
- Mirror fold: on 68040 boards an address in $02100000–$0211FFFF becomes address −
  $00100000; otherwise unchanged.
- Undecoded window **[compat]**: on 68040 boards, $02200000–$0221FFFF reads 0 and writes are
  dropped (the ROM probes $02200000; NeXTSTEP writes $02210000–3). Checked last, only
  after everything else failed to decode.
- NextBus decode: outside ≥ $F0000000 and $20000000–$7FFFFFFF → not NextBus. Inside: if
  the top byte is $F0 and the low 24 bits ≥ $FFFFE8, register = address AND $1F; otherwise
  NextBus space with no register (bus error).
- Memory-write-function aliases (non-turbo monochrome only): $10000000–$1FFFFFFF → target
  ramBase OR (address AND $03FFFFFF), function (address >> 26) AND 3;
  $0C000000–$0FFFFFFF with (address AND $FFFFFF) < video size → target videoBase OR
  (address AND videoMask), function (address >> 24) AND 3.
- Combined byte (function f, old byte a, new byte b), applied to each of the four 2-bit
  pixels independently with integer division:
  f 0: (a·b + 1) / 3; f 1: min(3, a + b); f 2: (a·(3 − b) + 1) / 3;
  f 3: 3 − ((3 − a)·(3 − b) + 1) / 3.
- Absent space: only for colour or turbo machines, and never inside
  $02000000–$0201FFFF: colour → absent (bus error); turbo → absent unless it is NextBus
  space.

#### 3.2.3 Byte read (address A)
In order:
1. A < $20000 → ROM[A]. $01000000–$0101FFFF → ROM[A − $01000000].
2. RAM range → RAM. Video window → video[A AND mask].
3. Write-function alias → $FF if function 0, else 0.
4. NeXTdimension present and A in board space (A >> 28 = 2 → board address A OR
   $F0000000) or slot space (top byte $F2 → A OR $0F000000): if the board address ≥
   $FF000000 set needsAttention; if ≥ $FFFFFFE8 → NBIC read (nil → bus error), else the
   board's byte read.
5. Device access begins (touch: if device time is not exact throw `DeviceTimeStale`
   before any effect; else needsAttention := true). D := mirror fold of A.
6. DMA byte register (68030 board only) → value. Board contains D → board read (3.5).
7. Absent → bus error.
8. $02020000–$02020003 → byte of NBIC control (big-endian). $02020004–$0202FFFF → bus
   error.
9. NextBus: register 8 → 0 (interrupt status always clear); 12 → NBIC interrupt mask;
   16, 20, 24, 28 → bytes of NBIC ID (most significant first); other registers → 0; no
   register → bus error.
10. Undecoded window → 0. Else halt `unmapped(A, read)`.

Word/long reads: fast paths when wholly inside RAM, or inside video (offset + size ≤
video size); NeXTdimension non-register addresses go to the board's word/long read (nil
→ bus error). Long reads of a 32-bit DMA register (3.4.6) touch the device and return it.
Everything else is composed of two words / two bytes, most significant first.

#### 3.2.4 Byte write
1. ROM ranges → halt `readOnly(A)`.
2. RAM → store, memoryWrites += 1. Video → store, memoryWrites += 1, videoWrites += 1.
3. Alias → read target byte, store the combined byte at the target (counts as a RAM or
   video write).
4. NeXTdimension: if the bus flagged the board idle, set needsAttention and clear the
   flag; register/board write as for reads (false/nil → bus error); memoryWrites += 1.
5. Touch device; D := fold. DMA byte write (68030 CSR) → done. Board contains D → board
   write.
6. Absent → bus error. $02020000–3 → NBIC control byte (big-endian merge);
   $02020004–7 → NBIC ID byte; $02020008–$0202FFFF → bus error.
7. NextBus register 12 → mask; 13–15 ignored; any other register or none → bus error.
8. Undecoded window → dropped. Else halt `unmapped(A, write)`.

Word write: RAM/video fast path; NeXTdimension non-register → idle check, board word write
(nil → bus error), memoryWrites += 1; else two byte writes. Long write: RAM/video fast path;
NeXTdimension as word; else D := fold; if D in $02000000–$022FFFFF touch the device; then in
order: 32-bit DMA register write; turbo ADB long write; $0200E000–$0200EFFF with (D AND $F) =
4 → one KMS data command; $0200F000–$0200FFFF with (D AND $F) = 4 → printer data; otherwise
two word writes.

#### 3.2.5 Device-time exactness and reset
- `needsAttention`: set by every access other than ROM/RAM/video (and by the cases above);
  the 68040 core ends its batch after the instruction that set it.
- `deviceTimeExact` false while the CPU runs a batch ahead of device time; a device access
  then throws `DeviceTimeStale` (the machine re-runs that instruction alone, 3.8.4).
- `resetDevices()`: if device time is not exact, defer (flag + needsAttention); else board
  reset and NBIC control/ID/mask := 0. `catchUp(instructions: n)`: with a deferred reset,
  advance n − 1, reset the devices, advance 1; else advance n.
- `tick()`, `quietInstructionCount()`, `advance(instructions:)` delegate to `BusTiming`.
- `syncSlotInterrupt()`: board remote interrupt := NeXTdimension host interrupt (if any).
- `dimensionIdle`: set by the machine from the i860's idle state (3.8.5).

#### 3.2.6 Host-facing accessors (forwarded to the board)
key(keycode, modifiers, down) → KMS; mouse(dx, dy, left, right) → KMS;
`keyboardMouseRecordPending`; SCSI target subscript by ID (get/set); `network`
(NetworkAttachment?) and `networkSpeed` (Mb/s, default 10); `floppyHasMedia`;
`insertFloppy(media?)`; `clockSeconds` (RTC seconds since 1970); `soundSink`;
`soundOutputActive`; `atcFrameCountsEnabled`; `pendingInterruptLevel()`;
`quietInstructionCount()`; `memoryWrites`, `videoWrites`.

#### 3.2.7 Picture (`rgbaFrame`, `rgba(video:color:turbo:screen:)`, `pictureBytes`)
Output width × height × 4, alpha 255. Row pitch in pixels (`BusMemory.rowPixels(turbo:screen:)`,
`NeXTBus.rowPixels`): 1152 for a standard non-turbo screen, else the screen width. `pictureBytes` = bytes from the start of video memory to the
end of the last pixel shown: with last = (height − 1) × pitch + width pixels, colour last × 2,
monochrome ceil(last / 4); never more than the video memory. `rgba` reads no byte past it.
- Colour: 16-bit big-endian pixel RRRRGGGG BBBBxxxx; each nibble × 17.
- Monochrome: 2 bits per pixel, most significant first, pitch/4 bytes per row; shade =
  255 − level × 85 (0 = white).

### 3.3 BusTiming (one `tick` per instruction)
State: device clocks, SCSI clocks, next microsecond due, Ethernet due (all 0).
Per tick (k = deviceClocksPerInstruction):
1. If the SCSI path is busy (not `scsiQuiet`): SCSI clocks += k; when ≥ 4, subtract 4 and run
   one SCSI DMA burst (3.4.7); if SCSI went quiet, SCSI clocks := 0. At most one burst per
   tick, at one burst per 4 device clocks. **[compat]** (two bursts without a guest
   instruction between them stall NeXTSTEP 3.3's SCSI driver).
2. clocks += k. While clocks ≥ microsecond due: due += base MHz; board microsecond
   (3.4.8); then, if active: sound output microsecond, DSP microsecond, SCC DMA
   microsecond; if the floppy event is due, the floppy event.
3. If the board wants an early Ethernet pass in s µs: Ethernet due := min(due, clocks + s ×
   base MHz). If clocks ≥ Ethernet due: run an Ethernet pass; due := clocks + (returned µs,
   or 500 if nil) × base MHz.

quietInstructions: 0 unless SCSI quiet; due := min(Ethernet due, microsecond due +
(board.quietMicroseconds − 1) × base MHz); result = max(1, ⌈(due − clocks) / k⌉) − 1. It is given the board's `outlook`
(quietMicroseconds, SCSI quiet), never the board: a board passed by
value, or asked through a non-mutating member from inside the bus, is copied whole (1.4 KB),
and this runs before every batch. `outlook` and `readDMAByte` are `mutating` for that reason
only; they change nothing.

advance(n): loop: q = min(left, quiet); if q > 0: clocks += q·k; if clocks passed the
microsecond due, crossed = (clocks − due) / base + 1, due += crossed × base,
board.pass(quietMicroseconds: crossed); left −= q. Then if left > 0, one full tick. The
result must equal n single ticks.

### 3.4 BoardRegisters

#### 3.4.1 Contents
Model, colour, turbo; BMAP (64 bytes); memory timing (5 bytes at $02006010); brightness
(4 bytes at $02010000; stored only); hardclock; device microseconds;
event counter (4 bytes) and its start time; SCR2 (4 bytes); RTC (`RTCSerial`, built from
the ROM, colour, turbo); KMS; SCC (3.6); DMA controller; ESP (NCR 53C90, the A variant on
68040 boards, with the SCSI targets); Ethernet; printer; TMC (turbo memory controller;
station = colour; `displaySize` = screen size unless standard); ADB; Bt463 RAMDAC; colour
video bytes (3); twisted-pair selection; optional floppy drive (68040 boards only) plus the
drive-less floppy state (main status, DOR, interrupt, poll deadline, CONFIGURE parameters,
SPECIFY bytes remaining, PERPENDICULAR pending); interrupt status and mask; DSP board.
At construction: DMA and Ethernet told turbo; KMS revision 1 on turbo else 0; Ethernet
reset; SCR2 reset value; DSP memory switch from SCR2 byte 3.

SCR2 reset value **[compat]**: turbo [0, 0, $10, $80], else zeros.
Turbo forced mask bits **[compat]**: $C22E7600 (always set in the stored mask, read back as 0).

#### 3.4.2 SCR1 / slot ID **[compat]**
SCR1 (long, $0200C000) = turbo: $F0004000 (colour) / $00004000; else 68040: $00013052
(colour) / $00012052; else $00010152. $0200C800: turbo → a copy of SCR1; else 0.

#### 3.4.3 Interrupt level (pending = status AND mask)
7 if pending AND $C0000000; 7 if pending AND $20000000 and SCR2 byte 2 bit 7; 6 if AND
$3FFC0000; 5 if AND $00038000; 4 if AND $00004000; 3 if AND $00003FFC; 2 if bit 1; 1 if
bit 0; else 0.
Named bits: remote (NextBus) interrupt $00010000 (level 5); DSP level 3 $40; DSP level 4
$4000; colour video retrace $2000; floppy $80; SCC $00020000.

#### 3.4.4 DSP interrupts
After any DSP-affecting access: clear $40 and $4000, then set per `DSPBoard.cpuInterrupts(
SCR2, BMAP[$0C])` (3.7.4).

#### 3.4.5 Turbo ADB, KMS and printer long writes
ADB long write: only turbo, an ADB address, aligned; refused → bus error. KMS data long
($0200E004 aliased every 16 bytes) and printer data long ($0200F004 likewise) go to those
packages.

#### 3.4.6 DMA register access
- 32-bit read: turbo and device address in $02000000–$0201FFFF with ((D − $02000000) AND
  $1EFFF) = $4050 → Ethernet saved limit; else the DMA package's register decode → its long.
- 32-bit write: DMA register decode → DMA long write.
- 68030 board only: byte read of a channel CSR = top byte of the CSR long; byte write v =
  CSR long write of v << 16 (commands in the second byte).

#### 3.4.7 SCSI burst (`scsiIO`)
If the ESP asks for a DMA flush, flush the SCSI channel. If the ESP is writing (to
memory→target direction): if its write prologue allows, the DMA sends bytes accepted by
the ESP; else the DMA receives bytes from the ESP. Then report completion (whether a burst
was filled). `scsiQuiet` = ESP DMA idle AND SCSI channel idle.

#### 3.4.8 Microseconds
`advanceMicrosecond()`: microseconds += 1; every 1,000,000 → RTC advances a second.
Vertical retrace at 68 Hz (every ⌊10^6/68⌋ µs, first 1,000 µs after reset): turbo → TMC
retrace; non-turbo monochrome → DMA video retrace; colour → if colour video byte 0 bit 1
(armed): set $2000 and disarm (one per arming). Floppy poll deadline reached → clear it;
main status := (status AND $F0) OR $80; floppy interrupt; status |= $80. Then ESP and
hardclock advance.
`quietMicroseconds` = µs until the earliest of: next retrace, next whole second, sound
output's next request (if active), next µs if DSP or SCC DMA active, floppy poll deadline,
floppy drive deadline, hardclock deadline, ESP selection remaining; at least 1.
`pass(quietMicroseconds: n)`: microseconds += n; ESP and sound output pass n.
Active flags: sound output (KMS), DSP (`DSPBoard.isActive`), SCC DMA (SCC transmit request
and DMA SCC data ready; one byte per µs moved from memory to the transmitter), floppy event
due (drive deadline ≤ now).

#### 3.4.9 Ethernet
`ethernetPassWanted()`: if the DMA reports an Ethernet start or the chip a mode write,
clear both and return the chip's pace when its speed > 10 Mb/s, else nil.
`ethernetIO`: link from (twisted-pair selected, thin-wire-only = not 68040) → one I/O pass
at the current microsecond; returns µs to the next pass or nil.

#### 3.4.10 Reset
Floppy reset (drive reset; DOR, CONFIGURE, SPECIFY, PERPENDICULAR, poll deadline, interrupt
cleared, status bit $80 cleared; main status kept); BMAP, memory timing, brightness zeroed;
hardclock reset; SCR2 := reset value; RTC interface reset (battery RAM kept); KMS,
DMA reset; interrupt status := 0; SCC, ESP, printer reset; retrace due := now + 1,000 µs;
colour video byte 0 := 0; TMC reset; fresh ADB; Ethernet reset; twisted pair off; mask := 0;
DSP board reset with SCR2 byte 3. Microseconds are not reset.

### 3.5 BoardRegisterIO (byte access; anything not contained halts `unmapped`)

#### 3.5.1 Contained ranges
$0200C000–3, $0200C800–3, $0200D000–3, $02007000–3, $02007800–3, $02006010–$02006014,
$02010000–3, the optical controller's registers (nothing behind them), $02008000–$02009FFF (DSP), $0200E000–$0200EFFF (KMS),
printer registers, SCC (3.6), colour registers, turbo TMC registers, turbo ADB,
floppy registers, ESP registers, Ethernet registers (turbo-aware), hardclock registers,
$0201A000–$0201BFFF (event counter), and on non-turbo 68040 boards BMAP $020C0000–$020C003F
(also reached as $820C0000–$820C003F).
- Colour registers: turbo colour → $0201C000–$0201DFFF, RAMDAC register (A AND 3). Non-turbo
  colour → within $02018000–$02019FFF, decoded with ((A − $02000000) AND $1E1FF):
  $18100–$18103 → RAMDAC (A AND 3); $18180 → video command (4); $18190 → DRAM timing (5);
  $18198 → VRAM timing (6).
- Floppy registers: $02014000–$02015FFF with d = ((A − $02000000) AND $1E12F) in
  $14100–$14108 → register d − $14100 (0–8).

#### 3.5.2 Reads (in this order)
1. Floppy with a drive: register 3 → turbo ? (colour ? 3 : 0) : 3; register 6 → turbo ?
   (colour ? $C0 : $F0) : $41 **[compat]** (board identity); others → the drive.
2. Floppy without a drive: register 8 → 0 on the 68030 board, else $04 (no drive); 68030
   board other registers → bus error; 0 → $82 if the floppy interrupt is pending else $02;
   1 → $C0; 2 → DOR AND $0F; 7 → 0; 3, 6 → identity as above; 4 → main status; 5 (FIFO) →
   main status := $80, interrupt cleared (status bit $80 too), returns 0.
3. DSP host port → `readHostPort`, then DSP interrupt update.
4. Printer, ESP, Ethernet (Ethernet bus errors re-thrown as `NeXTBusError` with their
   address/direction; the DMA's saved nibble is supplied).
5. Event counter: lane = A AND 3; reading lane 0 latches (microseconds − start) AND $FFFFF
   big-endian into all four bytes; return byte[lane].
6. Hardclock; optical registers read 0 (MacXT has no optical drive or controller); turbo ADB (long read of A AND $FC, nil → bus error; byte lane of it);
   TMC; colour (RAMDAC read or video byte).
7. KMS; SCC; brightness; memory timing; interrupt status byte (big-endian); interrupt mask
   byte (turbo: mask without forced bits); SCR2 byte; SCR1 byte; slot ID (3.4.2).
8. BMAP byte at offset (A AND $7FFFFFFF) − $020C0000; offset $34 reads with bits $30
   replaced: $10 when a network is attached, else $20 **[compat]**.

#### 3.5.3 Writes (in this order)
1. Floppy with a drive → the drive (with the current microsecond).
2. Floppy without a drive **[compat]**:
   - 8: bit $20 → floppy reset; otherwise ignored.
   - 68030 board other registers → bus error.
   - 5 (FIFO): if PERPENDICULAR pending → consume (clear); else if SPECIFY bytes remain →
     decrement; else if CONFIGURE collecting: the third parameter byte must be 0 (else halt
     unmapped); append; at three bytes, if parameter 2 (index 1) has bit $10 (polling
     disabled) cancel the poll deadline; stop collecting. Else a command: $03 SPECIFY (2
     bytes follow), $12 PERPENDICULAR (1), $13 CONFIGURE (3); anything else halts unmapped.
     Always main status |= $80.
   - 7 (CCR): ignored.
   - 4 (DSR): bit 7 (software reset) → clear CONFIGURE/SPECIFY/PERPENDICULAR, clear interrupt
     (and status $80), main status := (status AND NOT $40) OR $80, poll deadline := now +
     1,000,000 µs.
   - 2 (DOR): store; if bit 2 (RESET_N) changed: clear the command state and interrupt;
     deadline := now + 1 s if bit 2 now set else none; if set, main status := (AND NOT $40)
     OR $80.
   - others halt unmapped.
3. DSP host port → `writeHostPort`, DSP interrupt update.
4. Printer, ESP, Ethernet.
5. Event counter: store byte; lane 0 also restarts the count (start := now).
6. Hardclock. Optical registers: the write is ignored.
7. Turbo ADB byte write → bus error. TMC write.
8. Colour: RAMDAC write; or video byte; video command (4) with bit 0 clears $2000.
9. KMS; SCC; brightness; memory timing; interrupt status byte (merged); interrupt mask byte
   (merged; turbo: OR forced bits).
10. SCR2 lane 0: bit $04 (remote interrupt) halts with "Unimplemented SCR2 control: remote
    interrupt"; bits 0–1 (software interrupts) copied to status bits 0–1 when they change;
    DSP control write (3.7.2); store; DSP interrupt update. Lane 1 on turbo: store, DSP
    interrupt update. Lane 2 (RTC serial): bit 0 clear → RTC interface reset; else start the
    interface on a 0→1 edge of bit 0, and on a falling edge of bit 1 (clock) exchange one
    bit: bit 2 sent, received bit replaces bit 2 in the stored value. Lane 3: DSP memory
    switch, store, DSP interrupt update. Other lanes: store.
11. Address ≥ $020C0000 (BMAP): offset $34 with bits $90 changing → all set selects twisted
    pair, both clear selects thin wire; store; offset $0C → DSP interrupt update.
    Writes to SCR1 and the slot ID are ignored.

### 3.6 SCC glue
Decode: $02018000–$02019FFF with (A AND $1FF) < 8. Offsets (A AND $1FF): 0 → channel B
control, 1 → channel A control, 2 → channel B data, 3 → channel A data (reads and
writes; writes to data transmit), 4–7 → the clock-select byte (stored and read back). After
every control/data access the SCC interrupt bit ($00020000) follows the chip's request line.
Reset resets the chip and clock byte. `transmitRequest` and `transmitRequested(byte)` serve
SCC DMA.

### 3.7 DSPBoard

#### 3.7.1 State
DSP (external RAM 32K words on 68040 boards, 8K on 68030); turbo flag; memory switched by
SCR2 (68040 boards); ATC frame-count filter (EmulatorAudio); SCR2 byte 0 as last written.
Host port: $02008000–$02009FFF, register = A AND 7 (DSP host interface registers 0–7).

#### 3.7.2 SCR2 byte 0 **[compat]**
Bit $80 running (clear = reset), $40 IRQB at DMA block end, $20 unpacked DMA. On a change of
bit 7: restart the ATC filter; rising → start the DSP in mode (NOT(value >> 3)) AND 3
(inverted bits 4:3 = MODB:MODA) and, on the 68030 board, enable external memory; falling →
reset the DSP (68030: disable memory).
Memory switch (68040 boards): enabled = (SCR2 byte 3 bit $20 set) == turbo.
Reset: control 0, DSP reset, filter restart, memory switch from SCR2 byte 3.

#### 3.7.3 Microsecond
Run 25 DSP clocks. Then up to 8 bytes while the DSP requests DMA and the channel is ready:
if the DSP's address counter is 0, reload it with 4 (unpacked on turbo) or 4 − dmaMode;
decrement; move one byte through host register 7 − counter; on non-turbo unpacked, after
the last data byte move one padding byte through register 4. A byte: direction to DSP when
the DSP's DMA direction is 2 (TREQ); from the DSP the byte is read from the register and
written to memory; to the DSP the byte from memory passes the ATC filter (16-bit words when
dmaMode = 2 and packed) and is written to the register. A block end with control bit $40
raises IRQB in the DSP.
`isActive` = (DSP running AND not parked) OR (DMA request AND channel ready).

#### 3.7.4 CPU interrupts (level3, level4)
HREQ = DSP host interrupt, TXD = transmit interrupt. Turbo: (false, HREQ OR (TXD AND SCR2
byte 1 bit $80)). Else if SCR2 byte 3 bit $40: 68040 → (false, (HREQ AND BMAP[$0C] bit
$20) OR (TXD AND BMAP[$0C] bit $10)); 68030 → (false, HREQ OR TXD). Else (HREQ, false).

### 3.8 NeXTMachine

#### 3.8.1 Construction and reset
`init(rom:, model:, machine = .cube, turbo = false, screen = .standard, scsiTargets = [:],
dimensionROM = nil, dimensionScreen = .standard, floppyDrive = false, speed = .normal)
throws`: requires 68040 (`needs68040`); the CD-ROM drive is the lowest SCSI ID whose
target is removable; build the bus; fresh processor; CPU reset (reads the vectors through
the bus).
`reset()`: fresh processor; instruction count, kernel-check window, last interrupt level,
input queue, pending motion and its due time, NeXTdimension sync state reset; i860 board
reset; bus idle flag off; device reset; shutdown flag and system-call handler cleared; CPU
reset. Counters: `instructions`, `idleInstructions`, `restInstructions`.

#### 3.8.2 Input
- `key(keycode, modifiers, down)` and `mouseButton(left:down:)` append to a FIFO (a button
  event records both buttons' current state). `mouseMove(dx, dy)` accumulates.
- Delivery (before each batch when anything is pending, only if the guest has read the last
  KMS record): the next queued event (key → bus.key; buttons → bus.mouse(0, 0, buttons) and
  remember the delivered buttons); otherwise, if motion is pending and instructions ≥ due:
  due := now + instructions for 16,000 µs; send one movement record (below) with the
  delivered buttons and subtract its effect from the accumulated motion.
- Mouse acceleration compensation **[compat]**: NeXTSTEP multiplies a record by a factor
  from size = max(|dx|,|dy|) + min/2: 1 for size ≤ 2, then 2, 4, 6, 8 for sizes 3–6, 10 for
  ≥ 7. Candidate steps: for (limit, factor) in (6,8), (5,6), (4,4), (3,2), (2,1), (1,1), every
  (dx, dy) in 0…limit² with size = limit, in that order. Choose: start with (0,0,1); if
  (min(63, |x|/10), min(63, |y|/10)) has size ≥ 7 use it with factor 10; then any candidate
  with dx·f ≤ |x|, dy·f ≤ |y| and (dx + dy)·f strictly greater than the current best's
  replaces it. Return signed (dx, dy) and the factor.

#### 3.8.3 Media
`Drive` = cdROM, floppy. `hasMedia(in:)`: CD → the CD target's media flag (nil without a
CD drive); floppy → bus floppy state. `insert(media?, in:)`: CD → insert into or eject a
copy of the target and store it back (no-op without a CD drive); floppy → bus insert.

#### 3.8.4 run(instructions: limit, skippingIdle: false)
Loop while remaining > 0:
1. Non-standard screen: every 1,000,000 instructions check: if the PC is in ROM and the CPU
   is in supervisor mode, open a 500,000,000-instruction window; while inside the window,
   apply `extendKernelVideoMemory` (3.9.4).
2. Deliver input if pending. NeXTdimension: if ≥ 32 instructions since the last sync, sync
   (3.8.5).
3. Interrupt level from the bus; if non-zero and not (7 while the last level was also 7),
   present it to the CPU. Remember the level. Stop if the CPU is stopped.
4. Batch size: 1 if the previous instruction touched a device; else min(remaining, quiet
   instructions + 1), capped by the NeXTdimension limit, by the instructions until the next
   mouse record when motion is pending (≥ 1), and with skipping, by what remains to reach
   the clean-run threshold.
5. Batch of 1 (or single forced): clear needsAttention; step; instructions += 1; shutdown
   watch; tick; single-next := needsAttention; clean run := 0 if single-next or memory was
   written, else + 1.
6. Skipping and clean run ≥ threshold: probe for an idle loop (up to min(batch, 64)
   instructions, each as a batch of 1): busy if an instruction did not complete, touched a
   device, wrote memory or changed SR's S/M/interrupt-mask bits ($2700); periodic when the
   whole CPU state equals the starting state; else unfinished. Periodic: threshold := 256;
   skip the rest of the batch (advance device time by it, count it as executed and idle;
   as rest time unless a NeXTdimension exists, then remember it for the board).
   Unfinished with a limit < 64: try again after the event. Otherwise: clean run := 0,
   threshold := min(2 × threshold, 65,536).
7. Otherwise run a batch (below); clean run += done if it completed fully, without device
   access or memory writes, else 0.
After the loop, sync the NeXTdimension.

Run batch(n): clear needsAttention; device time inexact; run the core for up to n; a
`DeviceTimeStale` ends it early and forces the next instruction single; device time exact;
instructions += done; shutdown watch at the PC; `catchUp(done)`; rethrow other errors.

`runStepwise(instructions:)` (reference used by tests): per instruction: deliver input,
NeXTdimension sync, interrupt as in step 3, step, tick. Both must give identical results.

#### 3.8.5 NeXTdimension synchronisation
Elapsed instructions × deviceClocksPerInstruction × 1000 (+ remainder) / base MHz →
nanoseconds (remainder kept); advance the board; if its kernel refused the screen patch,
halt `dimensionScreenUnsupported`; if the board did no work, add the instructions skipped
since the last sync to rest time; bus idle := i860 idle. Always bring the slot interrupt
up to date. Batch limit: 512 × speed; while the i860 idles, up to the board's next retrace
converted to instructions (not below 512 × speed). The first host write to the board while
it idles ends the batch (3.2.4).

#### 3.8.6 Shutdown detection
Every 4,096 instructions the system-call handler := the RAM long at VBR + 36 × 4 (TRAP #4).
After each step/batch: when not shutting down, act only if the PC equals that handler and
the CPU is in supervisor mode: D0 = 55 (reboot) → shutting down; D0 = 37 (kill) → read the
three user-stack longs after the return address (through the 68040's user translation
tables: TC bit 15 enables, bit 14 selects 8 KiB pages; root/pointer/page descriptors with
resident bits, indirect descriptors followed once); shutting down if (long1 = 1 and long2
= 18) or (long2 = 1 and long3 = 18) (kill(1, SIGTSTP)). While shutting down, the flag
clears when the PC is back in ROM in supervisor mode. `isShuttingDown` is read-only.

### 3.9 Larger screens (`NeXTBus` extension) **[compat]**

#### 3.9.1 Sizes
row bytes = width × 2 (colour) or width / 4; spare rows after the picture = 104 (turbo) or
78; early-globals reserve (monochrome) = $800 (turbo) or $5800.
`videoMemoryBytes` = next power of two ≥ row bytes × (height + spare) + reserve.

#### 3.9.2 ROM display description (`describingScreen(screen, rom, turbo, color)`)
1. Monochrome: first move the early globals (3.9.3) to the new video size.
2. Scan the original image on even offsets for `MOVEQ #n,Dk; MOVE.L Dk,804(A0)` with n = 2
   (colour) or 16 (monochrome): bytes (0x70 | k<<1), n, $21, ($40 | k), $03, $24. Find the
   first RTS ($4E75) within $300 bytes. The body must contain the 8 bytes 21 7C 00 00 04 60
   03 2C (MOVE.L #1120,812(A0)) and the 6 bytes 11 68 00 09 03 4C (MOVE.B 9(A0),844(A0) —
   the hook) on even offsets.
3. For each match generate code: MOVE.L #value,field(A0) (21 7C, long, field word) for
   fields 808 row, 812 width, 816 width, 820 height, 876 shown bytes (row × height), 880
   base + shown, 884 base + shown, 888 row × spare; then the original bytes from the hook
   through the RTS. Base = $0C000000 (turbo), $2C000000 (colour) or $0B000000. Place it at
   the next free ROM offset starting $1F000; the area must be all zeros and inside the
   ROM, else `screenUnsupported`. Replace the hook with JMP $01000000 + offset (4E F9 +
   long).
4. No match → `screenUnsupported`.
5. If the original's long at 26 equals the CRC-32 (reflected, polynomial $EDB88320, initial
   $FFFFFFFF, final complement) of bytes 30… of the original, store the new image's CRC there.

#### 3.9.3 Early globals (monochrome ROMs)
Each pattern found (even offsets) has the long at `at` increased by (video bytes − $40000):
DF FC 00 03 F8 00 (at 2); 06 84 00 03 FE 00 (2); 06 80 00 04 00 00 27 40 00 E8 (2); 4F F5 01 70
0B 03 F8 00 (4); 2A 3C 0B 03 A8 00 4A AE 00 10 (2); 27 7C 0B 03 AC 00 00 E8 (2); 27 7C 0B 03 AC
00 00 EC (2). Absent patterns change nothing.

#### 3.9.4 Kernel patches (`extendKernelVideoMemory`)
Every occurrence of each pattern within the first 2 MiB of RAM gets `value` written at
offset `at`; searching continues after the pattern. rowLongs = width / 16.
- Turbo: 2A 3C 00 20 00 00 9A A9 00 48 (at 2) → video size; 20 3C 00 00 03 A8 0C 79 01 39
  (2) → height + 104. Colour also: 7A 20 48 45 9A AA 00 48 25 45 00 54 (at 0) → 25 7C, long
  (video size − row bytes × height), 00 54, 4E 71, 4E 71. If rowLongs ≤ 127: 01 39 7A 46 2D
  45 FF (3) → rowLongs; plus the OPENSTEP pointer patterns with the turbo offset.
- Non-turbo (row = width × 2, shown = row × height, all values as longs): 26 3C 00 00 04 60
  24 3C 00 00 04 80 28 3C 00 00 03 40 (0) → 26 3C w 24 3C w 28 3C h; 66 06 20 3C 00 00 03 8E
  90 84 (4) → h + 78; 66 06 20 3C 00 00 09 00 21 40 00 04 (4) → row; 21 7C 00 00 04 60 00 08
  (2) → w; 66 06 20 3C 00 00 04 80 21 40 00 0C (4) → w; 21 7C 00 00 03 40 00 10 (2) → h; 66
  06 20 3C 00 1D 40 00 21 40 00 48 (4) → shown; 66 08 00 80 00 1D 40 00 60 06 (4) → shown; 66
  0C 22 40 43 F1 0E 00 20 09 E1 80 60 08 (0) → 20 3C (row × 78) 60 0E. OPENSTEP 4.2
  equivalents: 24 3C 00 00 04 60 22 3C 00 00 04 80 26 3C 00 00 03 40 (0) → 24 3C w 22 3C w 26
  3C h; 66 06 20 3C 00 00 03 8E 90 83 (4) → h + 78; 66 06 20 3C 00 00 09 00 23 40 00 04 (4) →
  row; 23 7C 00 00 04 60 00 08 (2) → w; 66 06 20 3C 00 00 04 80 23 40 00 0C (4) → w; 23 7C 00
  00 03 40 00 10 (2) → h; 66 06 20 3C 00 1D 40 00 23 40 00 48 (4) → shown; 66 08 06 80 00 1D
  40 00 60 06 (4) → shown; 30 7C 00 4E 66 0A 41 F0 8E 00 20 08 E1 80 60 0C (0) → 20 3C (row ×
  78) 60 14. If rowLongs ≤ 127: 66 06 7A 48 2D 45 FF (3) → rowLongs, plus the OPENSTEP
  pointer patterns with the non-turbo offset.
- OPENSTEP pointer patterns (one byte, rowLongs): 7A 46 2D 45 FF F8 0C 46 01 39 66 06 7A 48
  2D 45 FF F8 (at 1 turbo / 13 non-turbo); 7E 46 3A 3C 01 39 BA 4A 66 02 7E 48 (1 / 11).

### 3.10 System information services
- Ports: report 3334, clipboard 3335 (gateway TCP, registered by the application).
- `SystemInfoReport(machine:)` text, one line each, ending with LF:
  "MacXT System Info"; "by Todd Bruss"; "CPU: Motorola 68040"; "Board: <machine type name>";
  "Super Charger: Nx (running machine)"; "CPU timing: M MHz equivalent"; "Timing model: 4
  clocks/instruction; not measured CPU MHz"; "Instruction budget: X million/device second"
  (Swift default Double formatting of instructionsPerSecond / 10^6); "RAM: R MiB installed";
  "RAM speed: Nx CPU transfer budget (not physical MHz)"; "FPU: <fpu>" (68040: "68040
  integrated FPU (emulated)"; 68030 "Motorola 68882 (emulated)"; others "None configured");
  "FPU speed: no independent clock model"; "Video RAM (CPU board): K KiB"; "Screen (CPU
  board): W x H"; "Screen colors (CPU board): 4,096 colors (12-bit)" or "4 grayscale shades
  (2-bit)"; "Video RAM speed: Nx CPU transfer budget"; "Network speed: S Mb/s (configured
  link)"; "Bus speed: Nx CPU/NextBus transfer budget; device clocks fixed"; "Device timing: 1
  microsecond ticks (unchanged by Super Charger)"; with a NeXTdimension: "NeXTdimension:
  Intel i860; Nx CPU/RAM/VRAM work budget", "NeXTdimension video RAM: K KiB",
  "NeXTdimension screen: W x H", "NeXTdimension colors: 16,777,216 colors (24-bit)"; finally
  "Disk speed: SCSI DMA at its own rate, unchanged by Super Charger".
- `SystemInfoService`: on open sends the report as UTF-8 and closes; ignores input.
- `SystemInfoClipboardService(report:, copy:)` (default copy = clear the general pasteboard,
  set the string): accumulates input; a chunk that would make the command longer than 6
  bytes, or a command that is not a prefix of "COPY\n", "TIME\n" or "BENCH\n", closes the
  connection. "TIME\n" → "TIME <host uptime, 9 decimals>\n", close. "BENCH\n" → benchmark text
  (or "CPU speed not verified: isolated workload failed.\n"), close. "COPY\n" → on the main
  actor copy the report; send "OK\n" or "ERROR\n"; close. After finishing, input is ignored;
  closed() drops the callbacks.
- `SystemInfoBenchmark`: ROM of 128 KiB zeros with reset vectors SSP $04010000, PC
  $00000100 and at $100 the loop ADDQ.L #1,$04000200; BRA.S −8. For each speed: three
  fresh machines; run 20,000 instructions (skipping idle); note the RAM counter and the
  event counter long at $0201A000; run 2,000,000 and time the host; require the instruction
  count, no idle instructions, counter + 1,000,000 and an advancing event counter (else
  error). Samples use the medians (guest seconds = event counter delta / 10^6). Text:
  "CPU speed verified" if every faster speed's guest-time ratio is within 15 % of its speed
  factor, else "CPU speed not verified"; then "2,000,000 instructions; isolated 68040/25
  MHz board."; "Median of 3 runs; RAM result checked; no guest restart."; per speed
  "%dx: %.4f guest s, %.4f host s; guest %.2fx, host %.2fx"; "Guest ratios verify timing,
  not host acceleration or all apps."

---

## Part 4 — Not modelled (machine core)
Cycle-accurate CPU/bus timing (fixed 4 clocks per instruction); memory timing registers'
effects; brightness; the $02200000 window's real device; NBIC interrupt status; SCR2's
remote interrupt (halts); a connected floppy controller's full command set without a drive
(only CONFIGURE, SPECIFY, PERPENDICULAR); 68000/68020/68030 machines (refused); video DMA
beyond retrace interrupts; NextBus boards other than one NeXTdimension in slot 2.

---

## Part 5 — `Emulator` (emulation thread)

### 5.1 Interface
`final class Emulator` (thread-safe through one lock; only the emulation thread touches the
machine after `start`).
- `enum Input`: `key(UInt8, modifiers: UInt8, down: Bool)`, `move(dx: Int, dy: Int)`,
  `button(left: Bool, down: Bool)`.
- `struct Snapshot`: `video` (the first `pictureBytes` of video memory), `dimension` (bytes?) , `dimensionEnabled`,
  `dimensionIsLatest`, `frame` (changes only when a picture changes), `instructions`,
  `programCounter`, `failure` (String?), `shuttingDown`, `ejections` ([Drive: Int]).
- `init(machine:)`: rate = `instructionsPerSecond`; slice = instructions for 1,000 µs;
  installs a `SoundBuffer` (`sound`, public) as the bus sound sink; initial snapshot = the
  first `pictureBytes` of video memory and PC; with a NeXTdimension, board picture bytes = rowPixels × height × 4, initial
  board snapshot zeros of that size.
- `longestDrawing` = 1.0 guest s, `drawingInterval` = 0.1 guest s (set before start).
- `start()`: a `Thread` named "MacXT emulation", 8 MiB stack, user-interactive QoS.
- `send(input)`, `insert(media?, in: drive)` (queued), `latest()` (copy of the snapshot),
  `stop()`, `reset()` (request), `isPaused` (get/set), `limitsSpeed` (get/set; "real speed").
- Constants: drawing piece 1,000 instructions; settled 10,000 instructions without picture
  writes. Picture writes = bus videoWrites + board vramWrites.

### 5.2 Run loop
Before the loop record which drives hold media. Each iteration:
1. Under the lock: return if stopped; take pending inputs, media changes, the reset request,
   paused; limited = realTime OR sound output active.
2. Apply media changes (errors ignored) and refresh the drive's loaded flag.
3. Reset requested: machine reset (failure := nil, or the error's description); clear the
   drawing state; drawingLimit := longestDrawing. (A pause leaves drawingLimit alone: a
   guest that was drawing without pause still is when it resumes.)
4. Paused or failed: publish with picture, not drawing, sleep 20 ms, restart the pacing
   origins, continue.
5. Deliver inputs to the machine (key / mouseMove / mouseButton).
6. If drawing and (instructions − drawingSince)/rate ≥ drawingLimit: publish a picture,
   stop drawing, drawingLimit := drawingInterval. Else every 1/60 host s publish status only.
7. Pacing: if reset, unpaced, or previously unpaced: origins := now/current position;
   wasUnpaced := not limited. Target = guestOrigin + (now − hostOrigin) × rate, capped at
   position + 30 ms worth (cap also moves the origins). If limited and position + slice >
   target: sleep min(2 ms, shortfall/rate), continue.
8. Run one slice: repeatedly `run(instructions: piece, skippingIdle: true)` where piece =
   1,000 while drawing else the rest of the slice. A run that executes nothing → failure "CPU
   stopped". New picture writes → lastWrite := now-count, start drawing (drawingSince =
   instruction count before the piece). No new writes while drawing for ≥ 10,000
   instructions → publish a picture, stop drawing, drawingLimit := longestDrawing.
9. A drive that was loaded and now has no media (and was not changed by the host) →
   ejections[drive] += 1 in the snapshot.
10. Unpaced: idleUntil := max(idleUntil, now − 5 ms) + (rest instructions added this slice)
   / rate; sleep if more than 1 ms remains (idle guest time passes in real time).

### 5.3 Publish(failure, picture)
With picture and new bus video writes since the last publish: compare the first
`pictureBytes` of video memory, in place, with the last published copy (memcmp); if
different, a copy of them becomes the new published video (a write that changes only memory
past the picture publishes nothing). Board: with
picture, enabled := board display enabled; if board VRAM writes changed and the shown part
differs, copy the first `dimensionBytes`. Under the lock: new video → snapshot.video, frame
+= 1, dimensionIsLatest := false; new board picture → snapshot.dimension, dimensionIsLatest
:= true; board picture or enabled change → dimensionEnabled, frame += 1; always update
instructions, PC, failure, shuttingDown.

---

## Part 6 — `EmulatorSession` and its helpers

### 6.1 Published state (main actor, `ObservableObject`)
model (68040), machine (cube; changing to another ROM kind while not restoring sets
romURL := roms[kind]), running, limitsSpeed (forwarded to the emulator), screenSizeChoice
(standard), romURL (a hand-chosen URL also becomes roms[kind]), hardDiskURL, cdURL
(private set), cdDrive (true), hasCDDrive, floppyURL / floppyLocked (private set),
networkOn (true), networkSpeed (10), superCharger (normal), machineSuperCharger, soundOn
(forwarded as `sound.isMuted`), atcSoundFix (true), dimensionURL (also becomes
roms[.dimension]), screen (`SessionScreen`, automatic), roms (written to the store when
remembering), machines (written to the store), savedName, managingMachines, logsStatus
(turning it on records the current status), notice, mouseCaptured, hasMachine, windowScale,
creatingDiskImage, hostDiscs (refreshed every 3 s). Every setup property change calls
`remember()`.
Constants: `shutdownNotice` = "Please wait for system shutdown"; powered-down marker =
description of `RTCSerial.Unsupported.powerDown`. Initial status "Choose a machine and disk
images, then Start."

### 6.2 init(store:, arguments: CommandLine.arguments)
scripted = any argument after the first begins with "--". remembers = store present AND not
scripted. Create the Metal renderer (failure: renderer nil, status "Metal initialization
failed: <error>"); renderer.onRefresh → `refresh()`. Load roms and machines from the store;
if remembering, apply `store.last` setup and its name (empty → nil). Start the host-disc
timer. If scripted:
- any `--cpu` not followed by "68040" → notice "MacXT supports only 68040 machines; --cpu
  requires 68040." and stop.
- machine := MachineType(color: `--color`, turbo: `--turbo`) (first, so its ROM follows);
  `--rom`, `--hd`, `--cd`, `--floppy` paths; cdDrive = no `--no-cd-drive`; floppyLocked =
  `--floppy-locked`; soundOn = no `--no-sound`; atcSoundFix = no `--no-atc-fix`; networkOn =
  no `--no-network`; `--network-speed N` if N ∈ Ethernet.speeds; `--super-charger N` (or
  alias `--super-turbo`) if N is a MachineSpeed; `--dimension PATH`; `--screen OPT` matched
  against `ScreenSize.all[].option` (else standard). Start if a ROM was given.

### 6.3 Setup mapping
`setup` getter builds `MachineSetup` (paths from URLs; atcSoundFix nil when on, false when
off; networkSpeed nil when 10; superCharger nil when normal else 2/4). Setter (with
`restoring` set, so nothing is remembered midway): copies every field; a screen not in
`ScreenSize.all` → standard; floppyLocked only with a floppy; invalid network speed → 10;
invalid Super Charger → normal; then remember once. `remember()` writes
`SavedMachine(name: savedName ?? "", setup:)` to `store.last` when remembering and not
restoring.
`screenSizeAtStart` = the choice if `takes(choice)` (standard, or model 68040) else standard.
`name(of: url)` = last path component + " (missing)" if the file does not exist. `cdName` =
the host disc's name for that URL, else `name(of:)`.

### 6.4 attach(view)
View input → emulator.send; capture changes → mouseCaptured; scale changes (async on main)
→ windowScale. Sets view.screen. Once: a 1 s repeating timer in the common run-loop modes
calling the display watch (6.9). `setWindowScale(p)` / `windowFits(p)` forward to the view.

### 6.5 insert(url?, in: drive, locked: false)
- CD: first `refresh()` (to consume guest ejections); the same URL again → nothing.
- CD with a disc attached to a running machine that has the drive and is not powered down →
  notice "Eject the CD-ROM inside the guest first (Workspace: Disk > Eject). MacXT will keep
  the disc attached until the guest ejects it." and nothing changes.
- Otherwise open the media (`SessionDiskActions.media`), set cdURL / floppyURL (+ locked
  only with a URL), pass to the emulator. A CD inserted into a running machine without the
  drive → notice "The disc will be in the CD-ROM drive after the next Start: this machine
  was started without the drive". Error → "Could not insert <file name>: <error>".
`insertBlankFloppy(bytes:)`, `newBlankHardDisk()`, `createBootableOpenStepCD()` delegate to
6.8. `url(in: drive)` returns the drive's URL.

### 6.6 start()
1. Model not 68040 → notice "Could not start: MacXT supports only 68040 machines. Choose a
   supported machine from the Machine menu." (logged). No ROM URL → nothing.
2. Stop and drop the emulator, App Nap activity, sound player, network; running /
   hasMachine / hasCDDrive false; notices cleared.
3. First missing file among ROM, hard disk, CD, floppy, dimension → notice "Could not start:
   <path> is missing".
4. SCSI targets: hard disk → writable disk at ID 0; CD drive (if cdDrive or a CD URL) at ID
   = number of targets so far, with the media. Every target's clockTime := now (Unix s).
5. `NeXTMachine(rom: contents, model, machine, screen: dimension ? standard :
   screenSizeAtStart, scsiTargets, dimensionROM, dimensionScreen: screenSizeAtStart,
   floppyDrive: true, speed: superCharger)`; machineSuperCharger := bus speed; insert the
   floppy (locked as chosen); atcFrameCountsEnabled := atcSoundFix.
6. Network on: `UserNetwork` with services on WebBrowserProtocol.port (WebBrowserService),
   3334 (SystemInfoService), 3335 (SystemInfoClipboardService), PostScriptPrintService.port,
   RawPostScriptPrintService.port; bus.networkSpeed := networkSpeed; attach.
7. Remember colour, turbo, CPU screen, board screen; view.screen; reset shown-frame state.
   Create the Emulator (limitsSpeed, mute), start it; begin a
   user-initiated-allowing-idle-sleep activity "A NeXT machine is running"; hasCDDrive =
   machine has a CD drive; SoundPlayer on the emulator's buffer; running, hasMachine true;
   report "Started <ROM file name>". Errors → notice and report "Could not start: <error>".
`togglePause()` toggles the emulator's pause and running := not paused. `reset()` requests
an emulator reset.

### 6.7 refresh() (every display refresh)
Take the snapshot. Show the board when it has a picture and (screen = NeXTdimension, or
automatic and the board was drawn last). On a new frame or a switch: hand the renderer the
board's shown video memory (`upload(board:enabled:screen:)`) or the snapshot's video
(`upload(video:color:turbo:screen:)`), unconverted (8.4), and set view.screen to that screen. Service the sound player. For each drive whose ejection
count changed: clear the CD URL (and media notice) or floppy URL/lock. Notice = failure ==
powered-down ? "Safe to quit MacXT" : "Halted: <failure>"; else shutdown notice while
shutting down; else the media notice; else "The picture cannot be drawn: <renderer
failure>". Once a host second: status "%@ | %d million instructions | PC $%08X" (state =
"Halted: …", "Running" or "Paused"), followed by " | sound: <missing> frames late, <dropped>
dropped" from the sound buffer's tally when either count is above zero, reported when it
changed. `report` stores the status and
writes to `DiagnosticLog` when logsStatus.

### 6.8 SessionDiskActions
- `choose(title, in: folder)`: open panel, title and message = title, directory ~/folder,
  files only, single selection.
- `newBlankHardDisk`: alert "New Blank Hard Disk Image", text "Size in MiB (16–2048). 1024
  MiB is 1 GiB. The OPENSTEP installer must initialize the new disk.", field "1024", buttons
  Continue/Cancel; non-integer or outside 16…2048 → alert of `DiskImageTools.ImageError.
  invalidSize`; save panel titled "Save a new hard disk image (existing files will not be
  replaced)", default "openstep-hd.img"; `DiskImageTools.createBlankHardDisk(at:mebibytes:)`;
  alert "Hard disk image created" with "<path>\n\nUse this disk for the next Start? The
  current machine and its disk will not be changed." buttons "Use for Next Start"/"Not Now"
  (first sets hardDiskURL). Errors → error alert.
- `createBootableOpenStepCD`: choose "Choose the OPENSTEP 4.2 User CD image (original stays
  unchanged)" in Downloads; `validateOpenStepCD`; save panel "Save a bootable CD copy
  (existing files will not be replaced)", default "<source name without extension>-m68k-
  boot.iso"; creating flag on; `createBootableOpenStepCopy` on a detached user-initiated
  task; alert "Bootable OPENSTEP CD copy created" with text "<dest>\n\nThe original is
  unchanged. Insert this copy? This replaces the CD in the current machine, if it has a
  CD-ROM drive.\n\nWith a hard disk at SCSI ID 0 and a Turbo ROM, boot at NeXT> using:\nbsd(1,0,
  0)sdmach rootdev=sd1", buttons "Insert Copy"/"Not Now"; flag off afterwards.
- `media(at:for:locked:)`: `Media(url:, writable: floppy and not locked)`; validated by
  building a CD-ROM `SCSITarget` or inserting into a scratch `Floppy`.
- `toolsDisk`: bundle resource "MacXTTools.img", else "Guest/MacXTTools.img" in the
  executable's folder or up to four parents above; else nil.
- `insertBlankFloppy(bytes:)`: save panel "Save the new floppy disk image", default
  "Floppy.img" in ~/Documents; write `bytes` zeros; insert; failure "Could not create <name>:
  <localized error>".

### 6.9 Display watch and diagnostics
- `SessionScreen`: automatic "Automatic", main "MegaPixel Display", dimension
  "NeXTdimension".
- `SessionDisplayWatch.watch(renderer, emulator, view, shownFrame, running)` (1 Hz): logs
  "Display: N frame(s) not reported finished within a second; drawing goes on without them"
  when `givenUp` grows, and "Display: Metal reported N frame(s) finished with an error, the
  last: <error|none>" when `errors` grows. Keeps the last `patience` + 1 stage samples.
  behind = (snapshot frame ≠ shown frame OR renderer has an unshown picture) AND committed
  frames unchanged since last second. inSight = window visible, not occluded, not
  miniaturised, display known awake. `DisplayWatchdog.check` (EmulatorDisplay package):
  recovered → "Display: pictures are shown again, %.0f s after the first one was not";
  frozen → "Display: THE PICTURE STANDS STILL. The machine has a picture that no frame has
  shown for P s, with the window in sight." plus a `sample`; otherwise (not in sight) →
  "Display: no frame shown for P s while the window is out of sight or its display asleep;
  the machine has a picture waiting."; both followed by the earlier and current stage lines,
  the view description and a machine line "machine: <halted (…)|running|paused>, picture %d
  published %.0f s ago, picture %d handed to the display[ and not shown]".
- `DiagnosticLog.shared`: appends "yyyy-MM-dd HH:mm:ss  <text>\n" to
  ~/Library/Logs/MacXT/MacXT-<pid>.log (created on demand), any thread. `sample()`: at most
  10 per process; runs `/usr/bin/sample <pid> 2 -file …/MacXT-<pid>-sample-<n>.txt` in the
  background (logging "Sample n was not taken: …" on failure) and returns the path, or "none
  (ten were taken already)".
- `MainThreadWatch.shared.start()` (once): a 1 s utility-queue timer driving
  `MainThreadPulse` (EmulatorDisplay): `.ask` → ping the main queue, log "Main thread:
  answers again after %.0f s" when it reports recovery; `.silent(waited)` → log "Main thread:
  no answer for %.0f s; the window, its picture and the watch of it stand still meanwhile\n
  sample: <path>".

---

## Part 7 — Setup persistence (`MachineSetup.swift`)
- `ROMKind`: standard "ROM", turbo "Turbo ROM", dimension "NeXTdimension EEPROM"; prompts:
  "Choose the NeXT ROM for the NeXTcube and the NeXTstation Color (Rev 2.5 v66, 128 KiB)",
  "Choose the NeXT ROM for the Turbo machines (Rev 3.x, such as Rev 3.3 v74)", "Choose the
  NeXTdimension board's 128 KiB EEPROM image". `MachineType.romKind` = turbo for turbo boards.
- `MachineSetup` (Codable, Equatable) fields and defaults: model 68040, machine cube, rom,
  dimension, screen standard, hardDisk, cd, floppy, floppyLocked false, realSpeed false,
  cdDrive true, network true, sound true, display automatic, atcSoundFix (nil = on),
  networkSpeed (nil = 10), superCharger (nil = off) stored under the key **"superTurbo"**.
  CPUModel, MachineType, SessionScreen encode as their raw strings.
- `SavedMachine` {name, setup}, id = name.
- `MachinePreset.all` (name, model, board, NeXTdimension): "NeXTcube" (cube); "NeXTcube with
  NeXTdimension"; "NeXTcube Turbo"; "NeXTcube Turbo with NeXTdimension"; "NeXTstation
  Color"; "NeXTstation Turbo Color" — all 68040.
- `MachineStore(defaults:)`; `standard` uses `UserDefaults.standard` when the bundle ID is
  "com.agentiloop.MacXT", else the suite of that name. Keys: "ROMs" = {kind raw value: path};
  "LastMachine" = SavedMachine; "Machines" = [SavedMachine]; values are JSON-encoded then
  stored as property-list objects; anything that does not decode reads as absent (empty list).
- Session operations: `savedMachine` = machine named savedName whose model, board and
  NeXTdimension presence still match; `isSelected(preset)` = no saved machine and match;
  `machineName` = saved name, else preset name, else "<model> <board>[ with NeXTdimension]";
  `select(preset)` (savedName nil, model, board, dimensionURL = roms[.dimension] if wanted);
  `select(saved)` (setup, name); `save(named:)` (trimmed, non-empty; replaces same name or
  appends; savedName); `rename` (trimmed, non-empty, unused); `delete`; `setROM(url, kind)`
  (roms; also romURL if it is the board's kind; dimensionURL if installed);
  `setBoard(installed)`; `askForROMs(dimension:)` (fill romURL from roms, else open panel;
  optionally ask for the EEPROM and install); `chooseROM(for:)` (panel in Downloads);
  `pick(preset)` = select + askForROMs; `saveCurrent()` alert "Save this machine as" with the
  text "The machine, its ROM and disks and the Machine menu's settings are saved under this
  name, and the Machine menu lists it.", default "<saved name>" or "My <machineName>",
  buttons Save/Cancel.
- Views: `MachineItems` (preset toggles; section "My Machines" with saved toggles, "Save
  Current as…", "Manage Machines…" disabled when none; menu "ROM Files" with "<title>: <file
  name|Choose…>"; menu "Custom" with "CPU: 68040", Board picker, "NeXTdimension Board"
  toggle). `MachineList` sheet: "My Machines", "No machines are saved." when empty, rows of
  an editable name (rename on Return), board (+ " with NeXTdimension"), Delete; footer "Press
  Return to rename." and Done; width 520.

---

## Part 8 — Application, menus and the guest view

### 8.1 Entry point (`MacXTEntry.main`)
1. Any `--cpu` not followed by "68040" → print "MacXT supports only 68040 machines; --cpu
   requires 68040." and exit 1.
2. `--web-host` → `WebHostServer.run()` (GuestBrowserHost).
3. `--probe-rom PATH`: headless probe. `--probe-limit N` (1…100,000,000, default 100,000;
   otherwise print "--probe-limit must be an integer from 1 through 100000000", exit 1);
   board from `--color`/`--turbo`; at most one of `--scsi-disk`/`--scsi-cdrom` ("Specify only
   one of --scsi-disk or --scsi-cdrom (one target at ID 0)", exit 1), needing a path not
   starting with "--" ("<flag> requires an image path", exit 1); load a read-only target at
   ID 0 and print "Read-only SCSI ID 0: <disk|CD-ROM>, N blocks of B bytes" (load failure
   "SCSI image load failed: <e>", exit 1). Build the machine ("ROM load failed: <e>", exit 1);
   print "ROM loaded, CPU 68040, reset PC=$XXXXXXXX". Run one instruction at a time up to the
   limit or until stopped, remembering the last 16 PCs. Error → "Probe halted after %d
   instructions at PC=$%08X: <e>", trace, exit 2. Else "Probe <CPU stopped (not proof of
   boot)|instruction limit reached (incomplete)>: %d instructions, PC=$%08X, stopped=<bool>",
   trace; exit 3 if not stopped. Trace: "Last attempted instruction PCs: $… …", "D0=$…" … line,
   "A0=$…" line, "SR=$XXXX".
4. Otherwise: regular activation policy, start `MainThreadWatch`, run the SwiftUI app.

### 8.2 Scene and menus
`WindowGroup("MacXT")` with `EmulatorView`, default size 1120 × 832, unified compact
toolbar without title, commands `MenuCommands` (session = focused scene object):
- **Machine**: MachineItems; "Real Speed" toggle; "Super Charger" submenu with the note
  "Applies on Next Start (Not Reset)" and an inline picker Off / 2× / 4×; "Screen Size"
  toggles for `ScreenSize.all` (by name, checked = screenSizeAtStart, disabled unless
  `takes`); "Show Display" picker (disabled without a NeXTdimension); "CD-ROM Drive",
  "Network" toggles; "Network Speed" picker over Ethernet.speeds labelled "N Mb", "1 Gb",
  "2.5 Gb" (disabled with the network off); "Sound", "ATC Sound Fix" toggles. All disabled
  without a session.
- **Disk**: "New Blank Hard Disk Image…"; "Create Bootable OPENSTEP CD Copy…" (while
  running: "Creating Bootable CD Copy…", disabled); CD items; floppy items.
- **Debug**: "Log Status".
- **Window** (after the size group): "N% Size" for 50, 75, 100, 125, 150, 200, checked at
  the current scale, disabled when it does not fit the display.
- `DriveItems` CD: "Insert CD-ROM Image…" (panel "Choose a CD-ROM image, such as an .iso
  file (read only)" in Downloads); "Use CD-ROM Drive" submenu of host discs (or "No Disc in a
  Drive of This Mac"); "Eject CD-ROM" (disabled without a disc). Floppy: "Insert Floppy Disk
  Image…", "Insert Floppy Disk Image Write-Protected…" (panel "Choose a floppy disk image of
  720 KB, 1.44 MB or 2.88 MB" + " (read only)" / " (it will be written to)"); "New Blank
  Floppy Disk" → "720 KB…", "1.44 MB…", "2.88 MB…" (Floppy.sizes 0–2); "Insert MacXT Tools
  Disk" (write-protected; disabled when not found); "Eject Floppy Disk".

### 8.3 Window (`EmulatorView`)
Session = `EmulatorSession(store: .standard)`. Content: `MetalScreen`, or "Metal
unavailable" placeholder; minimum 560 × 416. Toolbar (small controls): machine menu (help
"The machine that Start builds: a ready-made one, or one you saved with its disks"); hard
disk button (name or "Hard Disk…"; panel "Choose a hard disk image (it will be written to)"
in Documents); CD menu (cdName or "CD-ROM…"); floppy menu (name or "Floppy…"); "Start"
(askForROMs then start); "Pause"/"Resume" and "Reset" (disabled without a machine); then a
spacer and the notice (the shutdown notice animated with 1–3 dots every 0.5 s, invisible
dots keeping width) and while captured "(esc)ape key exits mouse". Sheet: MachineList.
Activates the app on appear.

### 8.4 Renderer and window sizes (`MetalDisplay.swift`)
- App `MetalDisplay` = EmulatorDisplay's renderer created at 1120 × 832; `upload(pixels,
  screen:)` passes the screen's width and height. `upload(video:color:turbo:screen:)` hands
  over CPU-board video memory as it lies: format `rgb444` (colour) or `gray2`, rows
  `BusMemory.rowPixels(turbo:screen:)` pixels apart; the picture must equal
  `NeXTBus.rgba` of the same bytes. `upload(board:enabled:screen:)` hands over the
  NeXTdimension's shown video memory as `rgbx`, rows `DimensionBoard.rowPixels(screen)` × 4
  bytes apart; a blanked display is uploaded as the black RGBA picture `DimensionBoard.rgba`
  gives. The CPU conversions stay as the reference the GPU's picture is tested against.
- `ScreenSize.windowScales` = [50, 75, 100, 125, 150, 200]; `windowContentSize(percent:)` =
  integer width·p/100 × height·p/100; `windowScale(contentSize:)` = the first scale within 1
  point in both dimensions, else nil; `startingWindowScale(fits:)` = the largest scale of at
  most 100 for which `fits` holds, else the smallest scale.
- `MetalScreen`: GuestView with the renderer's device, BGRA8, black clear colour, renderer
  delegate, continuous drawing at up to 120 fps; `session.attach`.

### 8.5 GuestView (MTKView)
- Accepts first responder and first mouse; tracking area for moves in the key window, also
  during drags.
- On entering a window: observers for window resign-key (release capture and keys), menu
  tracking begin and app resign-active (release keys); then asynchronously remove
  full-size-content style and fit the window. (The source also has stderr debug prints
  marked TEMP around window closing and fitting; they are diagnostics, not behaviour.)
- Fit: content aspect ratio = screen size; scale = `startingWindowScale` with the view's
  `fits` (100 % when the window has no display to measure against); report scale. `screen`
  changes refit.
- `setScale(p)` (not in full screen): content size per 8.4, keep the top-left corner, clamp
  into the visible frame of the window's (or main) display. `fits(p)` = frame fits the
  visible frame. Every frame-size change reports the scale.
- Key map (macOS virtual key → NeXT code): 0→39 1→3A 2→3B 3→3C 4→40 5→3D 6→31 7→32 8→33 9→34
  11→35 12→42 13→43 14→44 15→45 16→47 17→48 18→4A 19→4B 20→4C 21→4D 22→4F 23→50 24→1C 25→1F
  26→4E 27→1D 28→1E 29→20 30→04 31→07 32→46 33→05 34→06 35→08 36→2A 37→2D 38→3F 39→2B 40→3E
  41→2C 42→03 43→2E 44→30 45→37 46→36 47→2F 48→41 49→38 50→26 51→1B 53→49 123→09 124→10 125→0F
  126→16 65→0C 67→25 69→15 75→28 76→0D 78→24 81→27 82→0B 83→11 84→17 85→14 86→12 87→18 88→13
  89→21 91→22 92→23 (NeXT codes hexadecimal). Unmapped keys are ignored.
- Modifiers byte: sides = flags raw AND $7E; control → $01; shift → (sides AND $06) or $02;
  caps lock → also $02; command → (sides AND $18) or $08; option → (sides AND $60) or $20.
- keyDown: Escape (53) while captured releases capture; repeats ignored; record key down
  with the modifiers. keyUp: key up. flagsChanged: when the byte changes send key 0 with the
  new byte, down = any newly set bit. performKeyEquivalent: while first responder, Command
  held, not Q (12), mapped → send down and up, handled.
- Mouse: a click when not captured (key window only) disassociates the cursor, hides it,
  sends the current modifiers, reports capture; that click is not sent. Captured: left/right
  down/up become button inputs; moves and drags add delta / scale (scale = min of view/screen
  ratios) to a remainder and send its integer part when non-zero.
- `releaseInput()`: re-associate and unhide the cursor, release both buttons, release keys,
  report capture off. Release keys: key-up for every key down (ascending code), then key 0
  with modifiers 0 if any modifier was down.

---

## Part 9 — Test-suite survey (`Tests/MacXTTests`, Swift Testing)
57 tracked files (ZZSuperChargerBoot and ZZTmp030 are the tracked ZZ files; ZZColorExplore,
ZZDarkForest, ZZDimensionBench and ZZIdleSoak exist only as untracked local files). Many tests are parameterised over `CPUModel.allCases` (only 68040 after the
narrowing in 2.1), `MachineType.allCases` and `MachineSpeed.allCases`. Tests gated by an
environment variable need private images and are skipped otherwise.

| File | Area pinned |
|---|---|
| MacXTTests | invalid ROM sizes, memory map and big-endian access, pixel order with padded rows, CPU reset/execution, Metal rendering at native and custom sizes |
| BoardRegisterTests | SCR1/slot ID immutability, BMAP lanes, bounded mapping, SCR2 software interrupts and lanes, interrupt priority, level-7 edge rule, reset keeps RAM/VRAM, memory timing, hardclock, event counter |
| BrightnessTests, VideoDMATests, DMATests, NBICTests, DeviceMirrorTests, ShortROMTests | brightness lanes/reset; video DMA pointers and armed retrace; DMA channel storage, CSR commands, Ethernet saved start; NBIC lanes, reserved bytes, slot space, bus error vectors; the BMAP mirror; zero-filled ROM upper half |
| KMSTests, GuestKeyTests | KMS commands, records, poll mask, magic keys, mouse records, input queueing, mouse steps never overshoot, sound buffer; GuestView releasing keys/modifiers on menu, resign and focus loss |
| SCCTests, Cube030Tests, PrinterTests, RTCSerialTests, NVRAMTests, NVRAMROMTests | Z8530 glue and resets, 68030-board quirks (SCC DMA, CSR byte), printer loopback, RTC serial protocol and host time, NVRAM layout/checksum |
| FloppyTests, FloppyConfigureTests, FloppySpecifyTests, FloppyPerpendicularTests, FloppyDriveTests, FloppyRewriteTests | the drive-less controller subset (3.5) and the drive-backed controller, media changes |
| ESPTests, ESPSelectionTimingTests, ESPTargetTests, SCSIDMATests, SCSITargetTests, SCSIWriteTests, CDROMDriveTests, DiskClockTests | SCSI controller, DMA bursts, targets, writable disks, CD drive and host discs, clock-time rewrite of stale file systems |
| EthernetTests, NetworkTests, NetInfoTests | MB8795 registers and loopback, user-mode network (ARP, BOOTP/DHCP, ICMP, DNS, TCP, UDP, gateway services), NetInfo |
| DSPBoardTests, DSPHostPortTests | IRQB at block end, host port values and mirror, SCR2 DSP bits |
| ColorStationTests, TurboBoardTests | identity and memory maps, RGBA conversion, retrace interrupt, Bt463, TMC, ADB, turbo Ethernet, KMS revision and floppy identity |
| DimensionTests, DimensionScreenTests, I860BootMatrixTests | NeXTdimension map, EEPROM, NBIC, slot access, cube requirement, time keeping, picture publication, bigger board screens and the refused-kernel halt |
| ScreenSizeTests, MemoryWriteFunctionTests | ROM description patch, early globals, kernel patches (NeXTSTEP and OPENSTEP), reset re-patching, search window, menu/option names, window scales; write-function truth tables and display |
| EmulatorTests, EfficiencyTests, SoundBufferTests, SuperChargerTransferTests | picture published only on change and only when finished, continuous drawers shown, batched run = stepwise run, idle skipping keeps time, host floppy ejection; Ethernet bulk vs bytewise, mouse search; sound render; Super Charger transfer ratios |
| SystemInfoTests | report text per speed/board/network speed, host timing without copying, benchmark bounds |
| MachineSetupTests, SessionNoticeTests, CDEjectSessionTests | remembered setup, per-kind ROMs, presets, saved machines, command line not remembered, missing files, undecodable defaults, "superTurbo" key; notices (safe to quit, why start failed, shutdown wait), disc/floppy insert-eject, CD drive left out, network on/off, mouse capture; live CD cannot be replaced by the host |
| WebBrowserTests | guest web frame conversion, run-length coding, change/scroll encoding, message framing, Tools image matches guest source, address entry, text smoothing |
| DiskBootTests, InstallerBootTests, ZZ* (ColorExplore, DarkForest, DimensionBench, IdleSoak, SuperChargerBoot, Tmp030) | environment-gated diagnostics and benchmarks with real disk/ROM images; not part of the normal run |
