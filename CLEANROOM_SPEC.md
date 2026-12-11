# MacXT application (`Sources/MacXT`) — Clean-Room Behavioural Specification

Subject: the executable target `MacXT` of the root `Package.swift`: the emulated NeXT
68040 machine that ties the device packages together (bus, board registers, device time,
run loop, screen-size patches, DSP board glue, guest information services), and the macOS
application around it (session, setup, display, menus).
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Status: **Part A (machine core) is complete. Part B (application layer: `Emulator`,
`EmulatorSession`, `Session*`, `MacXTApp`, `MachineSetup`, `MetalDisplay`,
`DisplayWatchdog`) is pending** and will be added to this file.

Scope of evidence: derived by reading the Part A source files listed below (MacXT HEAD
f16b38b). Every device package used has its own `Packages/<Name>/CLEANROOM_SPEC.md`; the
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

## Part 1 — File inventory

| File | Lines | Part | Responsibility |
|---|---|---|---|
| `Package.swift` (root) | — | — | Tools 6.0, macOS 14+, executable `MacXT`, test target `MacXTTests`. Depends on all 22 `Packages/*` plus `../M68K`, `../I860`, `../DSP` (and the `EmulatorMediaHost` product). |
| `Processor.swift` | 42 | A | `CPUModel` (only 68040 selectable) and `Processor`, a thin wrapper over the M68K library's `MC68040`. |
| `MachineTypes.swift` | 58 | A | `MachineSpeed` (1×/2×/4×), `MachineType` (four boards), `NeXTBusError`, `MachineError` and its messages. |
| `SCC.swift` | 56 | A | NeXT address decode, clock byte and interrupt routing around the Z8530 package. |
| `BusMemory.swift` | 143 | A | Static helpers: undecoded window, BMAP mirror fold, NextBus slot register decode, memory-write-function aliases and truth tables, absent-space rule, video → RGBA. |
| `NeXTBus.swift` | 512 | A | `NeXTBus` (conforms to `M68KBus`): ROM/RAM/video maps, NBIC, NeXTdimension slot, device dispatch, device-time exactness, timing constants, host-facing accessors. |
| `BusTiming.swift` | 90 | A | Device time per instruction: SCSI bursts, microsecond ticks, optical ECC steps, Ethernet passes, quiet-time fast-forward. |
| `BoardRegisters.swift` | 475 | A | Board state: every on-board device, interrupt status/mask and level encoder, SCR1/SCR2, BMAP, event counter, retrace, device-time hooks, reset. |
| `BoardRegisterIO.swift` | 398 | A | Byte read/write decode of the board register space, including the drive-less floppy controller subset. |
| `DSPBoard.swift` | 206 | A | Board side of the DSP56001: host port, SCR2 DSP bits, memory switch, DMA byte movement, CPU interrupt routing. |
| `NeXTMachine.swift` | 449 | A | `NeXTMachine`: CPU + bus, input queueing and mouse acceleration compensation, media changes, batched run loop with idle-loop skipping, NeXTdimension sync, shutdown detection. |
| `ScreenSize.swift` | 314 | A | `NeXTBus` extension: larger-screen video memory size, ROM display-description patch with CRC fix, early-globals move, kernel patches. |
| `SystemInfo.swift` | 187 | A | Guest services on gateway ports 3334/3335: system report, clipboard copy, uptime, isolated speed benchmark. |
| `Emulator.swift` | 316 | B | Pending. |
| `EmulatorSession.swift` | 512 | B | Pending. |
| `SessionDiskActions.swift` | 120 | B | Pending. |
| `SessionDisplayWatch.swift` | 92 | B | Pending. |
| `MacXTApp.swift` | 317 | B | Pending. |
| `MachineSetup.swift` | 339 | B | Pending. |
| `MetalDisplay.swift` | 269 | B | Pending. |
| `DisplayWatchdog.swift` | 91 | B | Pending. |
| `Tests/MacXTTests/*.swift` | 57 files, 10,147 lines | B | Surveyed in Part B. |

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
- `tick()`, `quietInstructions`, `advance(instructions:)` delegate to `BusTiming`.
- `syncSlotInterrupt()`: board remote interrupt := NeXTdimension host interrupt (if any).
- `dimensionIdle`: set by the machine from the i860's idle state (3.8.5).

#### 3.2.6 Host-facing accessors (forwarded to the board)
key(keycode, modifiers, down) → KMS; mouse(dx, dy, left, right) → KMS;
`keyboardMouseRecordPending`; SCSI target subscript by ID (get/set); `network`
(NetworkAttachment?) and `networkSpeed` (Mb/s, default 10); `floppyHasMedia`;
`insertFloppy(media?)`; `clockSeconds` (RTC seconds since 1970); `soundSink`;
`soundOutputActive`; `atcFrameCountsEnabled`; `pendingInterruptLevel()`;
`quietInstructionCount()`; `memoryWrites`, `videoWrites`.

#### 3.2.7 Picture (`rgbaFrame`, `rgba(video:color:turbo:screen:)`)
Output width × height × 4, alpha 255. Row pitch in pixels: 1152 for a standard non-turbo
screen, else the screen width.
- Colour: 16-bit big-endian pixel RRRRGGGG BBBBxxxx; each nibble × 17.
- Monochrome: 2 bits per pixel, most significant first, pitch/4 bytes per row; shade =
  255 − level × 85 (0 = white).

### 3.3 BusTiming (one `tick` per instruction)
State: device clocks, SCSI clocks, next microsecond due, Ethernet due, optical due (all 0).
Per tick (k = deviceClocksPerInstruction):
1. If the SCSI path is busy (not `scsiQuiet`): SCSI clocks += k; when ≥ 4, subtract 4 and run
   one SCSI DMA burst (3.4.7); if SCSI went quiet, SCSI clocks := 0. At most one burst per
   tick, at one burst per 4 device clocks. **[compat]** (two bursts without a guest
   instruction between them stall NeXTSTEP 3.3's SCSI driver).
2. clocks += k. While clocks ≥ microsecond due: due += base MHz; board microsecond
   (3.4.8); then, if active: sound output microsecond, DSP microsecond, SCC DMA
   microsecond; if the floppy event is due, the floppy event.
3. If clocks ≥ optical due and an ECC step ran: optical due := clocks +
   ⌈eccStepClocks × base MHz / 25⌉ (eccStepClocks from NeXTOpticalController).
4. If the board wants an early Ethernet pass in s µs: Ethernet due := min(due, clocks + s ×
   base MHz). If clocks ≥ Ethernet due: run an Ethernet pass; due := clocks + (returned µs,
   or 500 if nil) × base MHz.

quietInstructions: 0 unless SCSI quiet; due := min(Ethernet due, microsecond due +
(board.quietMicroseconds − 1) × base MHz), and min with optical due if an ECC step is
pending; result = max(1, ⌈(due − clocks) / k⌉) − 1.

advance(n): loop: q = min(left, quiet); if q > 0: clocks += q·k; if clocks passed the
microsecond due, crossed = (clocks − due) / base + 1, due += crossed × base,
board.pass(quietMicroseconds: crossed); left −= q. Then if left > 0, one full tick. The
result must equal n single ticks.

### 3.4 BoardRegisters

#### 3.4.1 Contents
Model, colour, turbo; BMAP (64 bytes); memory timing (5 bytes at $02006010); brightness
(4 bytes at $02010000; stored only); optical controller; hardclock; device microseconds;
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
due (drive deadline ≤ now), optical ECC pending.

#### 3.4.9 Ethernet
`ethernetPassWanted()`: if the DMA reports an Ethernet start or the chip a mode write,
clear both and return the chip's pace when its speed > 10 Mb/s, else nil.
`ethernetIO`: link from (twisted-pair selected, thin-wire-only = not 68040) → one I/O pass
at the current microsecond; returns µs to the next pass or nil.

#### 3.4.10 Reset
Floppy reset (drive reset; DOR, CONFIGURE, SPECIFY, PERPENDICULAR, poll deadline, interrupt
cleared, status bit $80 cleared; main status kept); BMAP, memory timing, brightness zeroed;
optical, hardclock reset; SCR2 := reset value; RTC interface reset (battery RAM kept); KMS,
DMA reset; interrupt status := 0; SCC, ESP, printer reset; retrace due := now + 1,000 µs;
colour video byte 0 := 0; TMC reset; fresh ADB; Ethernet reset; twisted pair off; mask := 0;
DSP board reset with SCR2 byte 3. Microseconds are not reset.

### 3.5 BoardRegisterIO (byte access; anything not contained halts `unmapped`)

#### 3.5.1 Contained ranges
$0200C000–3, $0200C800–3, $0200D000–3, $02007000–3, $02007800–3, $02006010–$02006014,
$02010000–3, optical registers, $02008000–$02009FFF (DSP), $0200E000–$0200EFFF (KMS),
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
6. Hardclock; optical; turbo ADB (long read of A AND $FC, nil → bus error; byte lane of it);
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
6. Hardclock. Optical (68030 board: register 4 write has bit 1 cleared).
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
`isActive` = DSP running OR (DMA request AND channel ready).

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

## Part 4 — Not modelled (Part A)
Cycle-accurate CPU/bus timing (fixed 4 clocks per instruction); memory timing registers'
effects; brightness; the $02200000 window's real device; NBIC interrupt status; SCR2's
remote interrupt (halts); a connected floppy controller's full command set without a drive
(only CONFIGURE, SPECIFY, PERPENDICULAR); 68000/68020/68030 machines (refused); video DMA
beyond retrace interrupts; NextBus boards other than one NeXTdimension in slot 2.
