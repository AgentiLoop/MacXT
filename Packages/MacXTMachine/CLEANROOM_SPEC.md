# MacXTMachine — Clean-Room Behavioural Specification

Subject: the package at `Packages/MacXTMachine/` (library product `MacXTMachine`): the
emulated NeXT 68040 machine itself — the processor on its bus, the board's registers and
devices, device time, the run loop — and the public interface the MacXT app drives it
through.
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

## Status: read this first

The package was made when MacXTCore was split into the machine and the app (MacXT d81a4fd).
Its sources moved from `Packages/MacXTCore/Sources/MacXTCore/` unchanged but for access
control and one new file, `MachineAccess.swift`.

- **Part 2.4 is new and current**: the public interface, written with the split.
- **Parts 2.1–2.3, 3 and 4 are the machine half ("Part A") of the application's
  Clean Room I specification**, moved here from the repository's top-level
  `CLEANROOM_SPEC.md` with their section numbers unchanged, so that the source files' headers
  ("written from CLEANROOM_SPEC.md (3.4)") and other documents' references still name the
  right sections. Their scope of evidence is the application's: the sources at MacXT HEAD
  4bc92e2, re-verified at 1f53b49. They have **not** been re-derived from the code since.

Where a piece of the machine has since become a module with a specification of its own, that
specification governs and the text here is kept as the record it was written from:

| Text here | Now governed by |
|---|---|
| 3.6 SCC glue | `Packages/MacXTBoard/NeXTSerial/CLEANROOM_SPEC.md` (`SerialPorts`) |
| 3.7 DSPBoard | `Packages/MacXTBoard/NeXTDSP/CLEANROOM_SPEC.md` |
| NBIC control, ID and slot registers in 3.2.3 (steps 8–9), 3.2.4 (steps 6–7) and 3.2.5 | `Packages/MacXTBoard/NeXTInterfaceChip/CLEANROOM_SPEC.md` |
| The floppy controller without a drive in 3.4.10, 3.5.2 (step 2) and 3.5.3 (step 2) | `Packages/MacXTChips/Floppy/CLEANROOM_SPEC.md`, Part 6 (`DrivelessFloppy`) |
| 3.9 Larger screens | Still this text; the code is `HDScreen` in `Packages/MacXTPlus/GuestPatches`, reached through `LargerScreen.swift` |
| `ScreenSize` | `Packages/MacXTHost/GuestScreen/CLEANROOM_SPEC.md` |
| What differs between the four boards — memory sizes, the video address and window, row pitch, whether the write-function aliases exist, the absent-space rule (3.2.1 steps 3, 5–7; 3.2.2); SCR1, the SCR2 reset value, the forced mask bits, the KMS revision, the retrace source (3.4.1, 3.4.2, 3.4.8); the floppy identity bytes (3.5.2 step 1) | The values: `Packages/MacXTBoard/NeXTcube/CLEANROOM_SPEC.md` and `Packages/MacXTBoard/NeXTstation/CLEANROOM_SPEC.md`, 3.1 each, held in a `BoardFacts` (`Packages/MacXTBoard/NeXTBoardFacts/CLEANROOM_SPEC.md`). What the machine does with each value is still this text |
| The NeXTdimension seam: which host addresses are the board's, which of them are registers and which the slot's chip, byte access to them and what a refusal is (3.2.3 step 4, 3.2.4 step 4, the word and long rules after them); how far the i860 runs for the host's instructions, the batch limit and what counts as rest (3.8.5); why a machine cannot take the board (3.2.1 step 3) and why it stops when the board's kernel refuses a screen (3.8.5) | `Packages/MacXTDimension/NeXTdimension/CLEANROOM_II.md`, section 5 (the same in its `CLEANROOM_SPEC.md`, 3.14–3.16): `DimensionBoard.address(forHost:)`, `isRegister`, `isSlotChip`, `hostByte`, `setHostByte`; `DimensionPace`; `Dimension.fitted`, `DimensionUnfit`. The machine keeps its own part: `needsAttention`, `dimensionIdle`, `memoryWrites`, `NeXTBusError`, and the texts of `needsCube` and `dimensionScreenUnsupported` |
| Where the colour registers answer (3.5.1) | `Packages/MacXTBoard/NeXTstation/CLEANROOM_SPEC.md`, 3.2 |
| The pixel formats and their conversion to RGBA (3.2.7) | NeXTcube 3.3 (2-bit gray), NeXTstation 3.3 (12-bit colour); the row pitch and the choice between them are still this text |

Known differences between Parts 3–4 and the code as it is now, found while moving it (each
checked against the source; the list is not claimed to be complete, and bringing Part 3 up
to date is open work):

1. **The clock (3.1).** The text gives the board clock as 25 MHz, 33 on turbo boards. The
   code runs 50 MHz, 66 on turbo boards (`NeXTBus.cpuFrequencyMHz`), and runs a non-turbo
   board at 25 MHz while its boot ROM executes (`romCPUFrequencyMHz`, `useCPUClock(inROM:)`,
   sampled by the machine every 1,000,000 instructions).
2. **Device access inside a batch (3.2.3 step 5, 3.2.5, 3.8.4).** The text has a device
   access throw `DeviceTimeStale` so that the machine re-runs the instruction alone. There is
   no such error now: the bus brings device time up to the instruction making the access and
   the batch ends after it (`runProgress`, `enterDeviceSpace`; `catchUp` does not pass that
   time twice).
3. **68030 boards.** The text describes 68030 variants in several places. The code refuses
   every processor but the 68040 (`MachineError.needs68040`).
4. **Optical registers (3.5.2 step 6).** The text says they read 0. The code holds a
   `NeXTOpticalController` (MacXTBoard) and passes reads and writes to it.
5. **Written since, as new sections** (3.10 is the application's and stays in the top-level
   document, so they begin at 3.11): the write counters and epoch of main memory and
   `codeVersion(at:)` for compiled code (3.11); guest loops run as host code (3.12); the
   transform applied to every disk read, the board speed the kernel reports, and the SSD
   kernel patch hook (3.13).
6. **Still not in the text:** compiled blocks (`NeXTMachine.blocks`; the cache is the `M68K`
   package's, the machine only passes it to the processor); the PV disk at $40000000 (the
   bus's side is specified in `Packages/MacXTPlus/PVBlock/CLEANROOM_SPEC.md`, 3.8); the boot
   command, boot drive and clock-RAM accessors (2.4 lists them).

Register addresses come from NetBSD `sys/arch/next68k/include/cpu.h` as the sources state;
register *behaviour* not documented there was fitted to what the NeXT ROMs, NeXTSTEP 3.3 and
OPENSTEP 4.2 read back, and is marked **[compat]**. Guest-binary byte patterns that the
emulator searches for and patches are facts about third-party binaries and are reproduced
exactly.

Notation: `$` = hexadecimal; all guest memory is big-endian; "device address" = the address
after the BMAP mirror fold (3.2.2). "Throws bus error" = the access raises a guest bus error
(`NeXTBusError`, which the 68040 core turns into an access-fault exception). "Halts" = a
host-side `MachineError` that stops the emulation.

---

## Part 1 — File inventory

| File | Lines | Responsibility | Specified in |
|---|---|---|---|
| `Package.swift` | 61 | Tools 6.0, macOS 14+. One target and library product `MacXTMachine`, built with `-enforce-exclusivity=unchecked`; test target `MacXTMachineTests`. Depends on `../M68K` and on modules of MacXTHost, MacXTChips, MacXTBoard (among them `NeXTBoardFacts`, `NeXTcube` and `NeXTstation`, from which it takes what differs between the boards), MacXTDimension and MacXTPlus. | — |
| `README.md`, `LICENSE`, `NOTICE.md`, `PROVENANCE.json` | — | What the package is and why it is one target; MIT licence; where the sources came from, with their SHA-256. | — |
| `Sources/MacXTMachine/Processor.swift` | 83 | `CPUModel` and `Processor`, a thin wrapper over the M68K library's `MC68040`. | 2.1 |
| `Sources/MacXTMachine/MachineTypes.swift` | 97 | `MachineType` (four boards), `NeXTBusError`, `MachineError` and its messages. | 2.2 |
| `Sources/MacXTMachine/NeXTBus.swift` | 679 | `NeXTBus` (conforms to `M68KBus`): ROM, RAM and video maps, the NeXTdimension slot, the PV disk, device dispatch, device time, timing constants, the host's side of the devices. | 3.1, 3.2 |
| `Sources/MacXTMachine/BusMemory.swift` | 109 | Static helpers: undecoded window, BMAP mirror fold, absent-space rule, memory-write-function aliases and truth tables, and the way to the boards' video → RGBA conversions (NeXTcube, NeXTstation). | 3.2.2 |
| `Sources/MacXTMachine/BusTiming.swift` | 130 | Device time per instruction: SCSI bursts, microsecond ticks, optical ECC steps, Ethernet passes, quiet-time fast-forward. | 3.3 |
| `Sources/MacXTMachine/BoardRegisters.swift` | 443 | Board state: every on-board device, interrupt status and mask and the level encoder, SCR1 and SCR2, BMAP, event counter, retrace, device-time hooks, reset. | 3.4 |
| `Sources/MacXTMachine/BoardRegisterIO.swift` | 337 | Byte read and write decode of the board register space. | 3.5 |
| `Sources/MacXTMachine/NeXTMachine.swift` | 493 | `NeXTMachine`: processor and bus, input queueing and mouse acceleration compensation, media changes, batched run loop with idle-loop skipping, NeXTdimension sync, shutdown detection. | 3.8; its public members in 2.4 |
| `Sources/MacXTMachine/MachineAccess.swift` | 127 | The rest of `NeXTMachine`'s public interface: what the app reads and sets without reaching the bus. | 2.4 |
| `Sources/MacXTMachine/LargerScreen.swift` | 32 | `NeXTBus`'s entry points into GuestPatches' `HDScreen`. Was `ScreenSize.swift`. | 3.9, 3.13 |
| `Sources/MacXTMachine/BoardClock.swift` | 21 | `NeXTBus`'s entry point into GuestPatches' `BoardClock`. | 3.13; GuestPatches `CLEANROOM_SPEC.md`, Part 3 |
| `Sources/MacXTMachine/SSDKernelPatch.swift` | 15 | The machine's side of GuestPatches' `SSDKernelPatch`: main memory and whether a PV disk is attached. | 3.13 (the patch itself: not yet specified, see GuestPatches `CLEANROOM_SPEC.md`, Part 1) |
| `Sources/MacXTMachine/RAMPages.swift` | 30 | Write counters for main memory, one per 4 KB page, for code compiled from it. | 3.11 |
| `Sources/MacXTMachine/HostRoutines.swift` | 142 | Two guest loops run as host code. | 3.12 |
| `Tests/MacXTMachineTests/*.swift` | 9 files, 977 lines | Swift Testing; see Part 5. | — |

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
`SystemInfoReport`, `SystemInfoService`,
`SystemInfoClipboardService` (3.10).

### 2.4 Public interface (must match exactly)

What other modules can see. Everything else in the package is internal; the tests reach it
with `@testable import MacXTMachine`.

**Value types**

| Declaration | Public members |
|---|---|
| `public enum CPUModel: String, Identifiable, Codable, Sendable, CaseIterable` | case `m68040` = "68040"; `id` (the raw value); `allCases` = [`m68040`]. Its `Codable` form is the raw string. |
| `public enum MachineType: String, CaseIterable, Identifiable, Codable, Sendable` | the four cases of 2.2; `id` (the raw value); `isColor`; `isTurbo`; `init(color:turbo:)`. Its `Codable` form is the raw string (saved machines hold it). |
| `public struct NeXTBusError: M68KAccessFault, Equatable` | `address`, `write`, `init(address:write:)`, `faultAddress`, `faultIsWrite`. |
| `public enum MachineError: Error, Equatable, CustomStringConvertible` | the cases and messages of 2.2. |
| `public struct Processor` | only its nested `public struct Registers: Equatable, CustomStringConvertible, Sendable` with `data` (D0–D7), `address` (A0–A7), `status` and `description` ("D0=$… … A7=$… SR=$…", uppercase hexadecimal without padding, separated by spaces). |

**`public final class NeXTMachine`** (not `Sendable`: one thread at a time drives it)

Building, running and input (behaviour in 3.8):

| Member | |
|---|---|
| `public enum Drive: Sendable, Hashable, CaseIterable` | `cdROM`, `floppy`. |
| `public init(rom: Data, model: CPUModel, machine: MachineType = .cube, turbo: Bool = false, screen: ScreenSize = .standard, scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil, dimensionScreen: ScreenSize = .standard, floppyDrive: Bool = false) throws` | 3.8.1. |
| `public let model: CPUModel` | |
| `public func reset() throws` | 3.8.1. |
| `public func run(instructions limit: Int, skippingIdle: Bool = false) throws` | 3.8.4. |
| `public private(set) var instructions: Int`, `idleInstructions: Int`, `restInstructions: Int`, `isShuttingDown: Bool` | 3.8. |
| `public var runsHostRoutines: Bool` | Whether batches run the guest loops of `HostRoutines` as host code; true at first. The result is the same either way. |
| `public var blocks: MC68040BlockCache?` | Compiled 68040 blocks (M68K), nil at first: nil interprets everything. The result is the same either way. |
| `public func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool)`, `mouseMove(dx:dy:)`, `mouseButton(left:down:)` | 3.8.2. |
| `public func hasMedia(in drive: Drive) -> Bool?`, `insert(_ media: Media?, in drive: Drive) throws` | 3.8.3. |

What the app reads and sets (`MachineAccess.swift`). Each member only passes on to the
processor, the bus or the board; none adds behaviour. "get/set" members store through to
the same place they read.

| Member | Answers |
|---|---|
| `programCounter: UInt32`, `isStopped: Bool` | The processor's. |
| `registerSnapshot: Processor.Registers` | D0–D7, A0–A7 (A7 the current stack pointer) and SR, now. |
| `translatesAddresses: Bool` | Bit 15 of the 68040's translation control register: a kernel has turned the MMU on. |
| `machineType: MachineType` | The board as built: `MachineType(color:turbo:)` of the bus's two flags (so a cube built with `turbo: true` answers `cubeTurbo`). |
| `color: Bool`, `turbo: Bool` | The bus's flags. |
| `cpuFrequencyMHz: Int` | The board clock MacXT runs: 66 on a turbo board, else 50 (Status, item 1). |
| `instructionsPerSecond: Int` | `cpuFrequencyMHz` × 1,000,000 / 4. |
| `func instructions(forMicroseconds: Int) -> Int` | ⌈microseconds × the clock in use now / 4⌉, where the clock in use is the ROM's while the boot ROM runs. |
| `mainMemoryBytes: Int` | The size of main memory. |
| `scsiServices: Int` | The board's count of SCSI DMA services so far. |
| `screen: ScreenSize` | The CPU board's screen. |
| `video: [UInt8]` | The CPU board's video memory, whole. |
| `pictureBytes: Int` | How many bytes of `video`, from its start, hold the picture on the screen. |
| `videoWrites: Int` | The bus's count of writes that changed video memory. |
| `func rgbaFrame() -> [UInt8]` | The picture as RGBA (3.2.2). |
| `static func rowPixels(color: Bool, turbo: Bool, screen: ScreenSize) -> Int` | Pixels from one row of CPU-board video memory to the next: on the standard screen the board's `standardRowPixels` (1152 on a non-turbo board, 1120 on a turbo one), else the screen's width. |
| `dimension: Dimension?` | The NeXTdimension board in slot 2, or nil. The object is the bus's own, not a copy. |
| `soundSink: SoundBuffer?` (get/set), `soundOutputRunning: Bool` | The keyboard/mouse/sound chip's sink and whether sound output is active. |
| `atcFrameCountsEnabled: Bool` (get/set) | The ATC sound filter on the DSP's DMA path. |
| `network: (any NetworkAttachment)?` (get/set), `networkSpeed: Int` (get/set) | The Ethernet's attachment and its speed in megabits a second. |
| `clockSeconds: Int` (get/set) | The clock chip's time in seconds since 1970. |
| `clockRAM: [UInt8]` (get/set) | The clock chip's 32 RAM bytes (the ROM's NVRAM). |
| `verboseBoot: Bool`, `bootCommand: String`, `bootDrive: String` (all get/set) | Fields of that NVRAM, as the clock module (`MC68HC68T1Clock`) defines them. |
| `pvBlock: PVBlockDevice?` (get/set) | The PV disk. Setting one installs the bus's read transform on it (PVBlock `CLEANROOM_SPEC.md`, 3.7). |

The app does not see `NeXTBus`, `BoardRegisters`, `BusTiming`, `BusMemory`, `HostRoutines`,
`RAMPages`, the machine's `bus` and `cpu`, `runStepwise`, `mouseStep` or `ssdKernelPatch`.


---

## Part 3 — Detailed behaviour (Part A)

### 3.1 Timing constants
- Board CPU clock 25 MHz (33 MHz turbo) = `baseCPUFrequencyMHz`; the core is untimed and
  every instruction counts as 4 device clocks (`clocksPerInstruction` = 4,
  `clocksPerMicrosecond` = 25). **[compat]** (fitted to the Rev 2.5 v66 ROM's delay loop
  test, which needs delay(1000) to take 899–1100 µs).
- `cpuFrequencyMHz` = base; `instructionsPerSecond` = cpuFrequencyMHz × 10^6 / 4.
- `instructions(forMicroseconds: µs, turbo)` = ⌈µs × (33 or 25) / clocksPerInstruction⌉.

### 3.2 NeXTBus

#### 3.2.1 Construction
`init(rom: Data, model = .m68040, machine = .cube, turbo = false, screen = .standard,
scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil, dimensionScreen = .standard,
floppyDrive = false) throws`:
1. turbo := requested OR machine.isTurbo. Timing with base 33 (turbo) or 25 MHz.
2. ROM must be exactly 65,536 or 131,072 bytes, else `invalidROM(n)`. A non-68040 model is
   allowed only for a non-turbo cube, else `needs68040`.
3. With a NeXTdimension ROM: `Dimension.fitted(rom:, screen: dimensionScreen, hasSlots:)`
   with the board facts' `hasNextBusSlots` (the board's module decides: a machine without
   NextBus slots gets `DimensionUnfit`, reported as `needsCube`). If the
   dimension screen is not standard, set every SCSI target's read transform to
   `DimensionBoard.describingScreen(dimensionScreen, inDriver:)` (patches the Window Server
   driver as it is read from disk), and the PV disk's to the form of it for bytes in memory.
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
4. NeXTdimension present and `DimensionBoard.address(forHost: A)` not nil (board space,
   A >> 28 = 2 → board address A OR $F0000000; slot space, top byte $F2 → A OR $0F000000):
   if `isRegister` (board address ≥ $FF000000) set needsAttention; then the board's
   `hostByte` (≥ $FFFFFFE8 the slot's chip, else the board's byte read; nil → bus error).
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
   flag; needsAttention for a register as for reads; the board's `setHostByte` (false →
   bus error); memoryWrites += 1.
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
Output width × height × 4, alpha 255. Row pitch in pixels (`BusMemory.rowPixels(color:turbo:screen:)`,
`NeXTBus.rowPixels`): 1152 for a standard non-turbo screen, else the screen width. `pictureBytes` = bytes from the start of video memory to the
end of the last pixel shown: with last = (height − 1) × pitch + width pixels, colour last × 2,
monochrome ceil(last / 4); never more than the video memory. `rgba` reads no byte past it.
- Colour: 16-bit big-endian pixel RRRRGGGG BBBBxxxx; each nibble × 17.
- Monochrome: 2 bits per pixel, most significant first, pitch/4 bytes per row; shade =
  255 − level × 85 (0 = white).

### 3.3 BusTiming (one `tick` per instruction)
State: device clocks, SCSI clocks, next microsecond due, Ethernet due (all 0).
Per tick (k = clocksPerInstruction):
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
dimensionROM = nil, dimensionScreen = .standard, floppyDrive = false)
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
4. Batch size: 1 if the prior instruction touched a device; else min(remaining, quiet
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
The arithmetic is the board's module's (`DimensionPace`, NeXTdimension `CLEANROOM_II.md`
5.2); the machine holds one `DimensionPace`, a new one at reset, and gives it its numbers.
`catchUp(board, to: instructions, cyclesPerInstruction: clocksPerInstruction, clockMHz: base
MHz)`: elapsed instructions × clocksPerInstruction × 1000 (+ remainder) / base MHz →
nanoseconds (remainder kept); the board advances; if its kernel refused the screen patch it
throws `DimensionUnfit`, and the machine halts with `dimensionScreenUnsupported`; else it
returns the instructions skipped since the last sync if the board did no work (0 if it
did), which the machine adds to rest time; bus idle := i860 idle. Always bring the slot
interrupt up to date. Skipped idle-loop instructions are told to it with `passedOver`
(3.8.4). Due when `isDue` (32 instructions since the last sync). Batch limit: `batchCap` —
512; while the i860 idles, up to the board's next retrace converted to instructions (not
below 512). The first host write to the board while it idles ends the batch (3.2.4).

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

### 3.11 Main memory's change counters (`RAMPages`, `NeXTBus.codeVersion`)

MacXT's own: no hardware has them and no manual describes them. They exist for code compiled
from guest memory (the `M68K` package's `MC68040BlockCache`), which must know that the page
its instructions came from has not changed; the contract is `M68KBus.codeVersion(at:)` of
that package ("a value that stays the same for as long as the 4 KB page holding the address
is not written by anything").

State:
- One wrapping 32-bit counter for each 4 KiB page of main memory: (RAM bytes >> 12) + 1
  counters, all 0 when the bus is made. They are held by an object (`RAMPages`), so every
  copy of the bus shares them and they stay at one address for the life of the machine.
- `ramEpoch`, a wrapping 32-bit number, 0 when the bus is made, kept by each copy of the bus.

Rules:
1. A store the processor makes into main memory (3.2.4: the byte, word and long paths, and a
   write-function alias whose target is main memory), at RAM offset i and w bytes wide:
   counter[i >> 12] += 1, then counter[(i + w − 1) >> 12] += 1. So a store inside one page
   adds 2 to that page's counter and a store across a page boundary adds 1 to each of the
   two.
2. Reads, and stores to ROM, video memory or devices, change neither.
3. Anything else that may change main memory advances `ramEpoch` by 1 and no counter:
   - every mutable use of the bus's `ram` (the PV disk's transfers, the guest patches of
     3.13 and 3.9.4, tests), once for each use, whatever it changes; reading `ram` does not;
   - DMA: after every `tick` and every `advance` (3.2.5), if the DMA controller's count of
     transfers that wrote memory (`memoryStores`, NeXTDMA) is not the one last seen.
4. `codeVersion(at: A)`: A in main memory → `ramEpoch` × 2^32 + the counter of A's page; A in
   the ROM (either place it answers, 3.2.3 step 1) → all 64 bits set, since the ROM never
   changes; any other A → nil (video memory and devices are never compiled from).

A consequence the rest of the machine keeps to: work done at intervals on main memory
(3.13) reads it and takes the mutable `ram` only when there is something to change;
otherwise every look would throw away all compiled code.

Tests: `RAMPagesTests.swift` of the application's tests (5.2).

### 3.12 Guest loops run as host code (`HostRoutines`)

MacXT's own. The contract is the `M68K` package's `M68KHostRoutines`: a routine recognises
its code by the instruction words in guest memory and leaves the processor, memory and the
bus exactly as that many single steps would. What each instruction does to the registers and
the condition codes is Motorola's (M68000 Family Programmer's Reference Manual, M68000PM/AD:
MOVE, SUBQ, TST, SUBI, Bcc); which loops are replaced, and the conditions below, are MacXT's.
`NeXTMachine.runsHostRoutines` (true at first) chooses whether batches (3.8.4) offer
instructions to these routines; single steps never do. The result is the same either way.

`claims(opcode)`: true for $36C0 and $22D8.

In both routines "the routine does nothing" means it answers false and the processor
executes the instruction itself. `limit` is the number of instructions the batch has left.
Every memory access goes through the bus (translated, counted and seen by the devices as
the instruction's own would be); before each access the bus is told how many of the batch's
instructions are done (`runProgress`, 3.2.5).

**The pixel loop** (OPENSTEP 4.2's Window Server, a run-length decoder; 65% of the processor's
time while a window is dragged):

    MOVE.W D0,(A3)+    36C0
    SUBQ.W #1,A1       5349
    TST.L  A1          4A89
    BNE.B  loop        66F8

1. The routine does nothing unless: limit ≥ 4; (PC AND $FFF) ≤ $FF8 (the four words on one
   page); A3 is even; and the words at PC + 2, + 4, + 6 read as above (a read that fails
   counts as different).
2. v := the low word of D0. kept := SR AND $FFF0 (X and the system byte stay).
3. While limit − done ≥ 4 and A3 is not one of the eight bytes of the loop ((A3 − PC) mod
   2^32 ≥ 8): write the word v at A3; A3 += 2.
   - If the bus then wants attention: PC := loop + 2, SR := kept with N and Z of v (MOVE's
     flags), done += 1, and the routine ends (true).
   - Else A1 −= 1 (all 32 bits), done += 4, SR := kept with N and Z of A1 (TST's flags). If
     A1 = 0: PC := loop + 8 and the routine ends.
4. A3, A1 and the count of instructions done are brought up to date however the routine
   ends, also when the write fails: the error then leaves with the processor at the MOVE.W
   of the pass that failed, as it was before it. Answer: done > 0.

**The copy loop** (the unrolled long copy of `bcopy`; 40 copies of it in OPENSTEP 4.2's kernel
and libraries, entered through a jump table into its eight moves):

    MOVE.L (A0)+,(A1)+  ×8   22D8 …
    SUBI.L #32,D0            0480 0000 0020
    BGE.B  loop              6CE8

1. The routine does nothing unless: limit ≥ 10; (PC AND $FFF) ≤ $FE8 (the twelve words on
   one page); words 1–11 after PC read as above (a move other than the loop's first fails
   this, the words after it being the loop's later ones); A0 and A1 are both multiples of 4.
2. While limit − done ≥ 10 and the 32 bytes to be written do not touch the loop's 24 bytes
   ((A1 − PC) mod 2^32 ≥ 24 and (PC − A1) mod 2^32 ≥ 32):
   - For each of the eight moves m = 0…7: read the long at A0, write it at A1, A0 += 4,
     A1 += 4, done += 1, condition codes N and Z of the long with V and C clear and X kept.
     If the bus then wants attention the routine ends with PC := loop + 2m + 2. If the read
     or the write fails, the error leaves with PC := loop + 2m and A0, A1 and the condition
     codes as they were before that move.
   - D0 := D0 − 32 with SUBI's flags (C and X = borrow, N, Z, V); done += 2. If N ≠ V the
     branch is not taken: PC := loop + 24 and the routine ends. Else PC := loop.
3. Answer: done > 0.

Tests: `HostRoutineTests.swift` of the application's tests (5.2) runs both loops with and
without the routines, for run lengths that end inside a pass, and compares everything.

### 3.13 The bus's and the machine's entries into the guest patches

The patches themselves are MacXTPlus's (`GuestPatches`, `PVBlock`) and are specified there or
in 3.9; here is only when the machine calls them. All are **[compat]**: changes to NeXT's
software in memory, never to a disk.

1. **Every disk read.** When the bus is made it builds one transform and gives it to every
   SCSI target (again whenever a target is put in, 3.2.6) and to the PV disk when one is
   attached: `StringTableFix.apply` to the data read, then, if the machine has a
   NeXTdimension with a screen other than NeXT's, `DimensionBoard.describingScreen`
   (NeXTdimension `CLEANROOM_II.md` 4.10). The guest never sees the unchanged bytes.
2. **The board speed the kernel reports** (`BoardClock.swift`). Every 1,000,000 instructions
   the machine calls the bus's `reportBoardClock`: `BoardClock.change` with RAM read-only,
   RAM base $04000000, the board's real speed from its facts, the speed MacXT runs (50 MHz,
   66 on a turbo board; Status, item 1) and the slot of the last change; a change, if there is one, is stored byte by byte and its
   slot remembered (GuestPatches `CLEANROOM_SPEC.md`, 3.3–3.4).
3. **A larger screen** (`LargerScreen.swift`): 3.9. `HDScreen.Unsupported` becomes
   `MachineError.screenUnsupported`.
4. **The SSD kernel patch** (`SSDKernelPatch.swift`). `NeXTMachine.ssdKernelPatch` is nil
   unless a test sets it (the app does not: its SSD converter writes a kernel file changed
   by `PVKernel.patched` instead). While it is set and not installed, before every batch the machine
   calls `installIfReady` with the PC, whether the processor is in supervisor state, main
   memory and whether a PV disk is attached; an error from it halts the machine. Machine
   reset calls its `reset()`. `init(kernel:)` here supplies the RAM base, $04000000. The
   patch itself is `GuestPatches`' and has no specification yet (its Part 1).

---

## Part 4 — Not modelled (machine core)
Cycle-accurate CPU/bus timing (fixed 4 clocks per instruction); memory timing registers'
effects; brightness; the $02200000 window's real device; NBIC interrupt status; SCR2's
remote interrupt (halts); a connected floppy controller's full command set without a drive
(only CONFIGURE, SPECIFY, PERPENDICULAR); 68000/68020/68030 machines (refused); video DMA
beyond retrace interrupts; NextBus boards other than one NeXTdimension in slot 2.

---

## Part 5 — Tests

### 5.1 `Tests/MacXTMachineTests` (this package)

| File | Tests | Behaviour pinned |
|---|---|---|
| `ColorConversionTests.swift` | `colorConversionMatchesEveryWord`; opt-in benchmark (`MACXT_COLOR_BENCHMARK=1`) | 12-bit colour video → RGBA for all 65,536 pixel words, at both row pitches. |
| `DisplayConversionTests.swift` | `monochromeConversionMatchesEveryPackedByte`; opt-in benchmark (`MACXT_DISPLAY_BENCHMARK=1`) | 2-bit monochrome video → RGBA for all 256 byte values, at both row pitches. |
| `CoreHotPathTests.swift` | `blendOracle`, `aliasWideWritesMatchOrderedBytes`, `aliasBoundaryWritesMatchOrderedBytes`, `aliasWritesPreserveCopiedMemory`, `aliasGuestExecutionMatchesStepwise`, `unchangedVideoAliasesKeepSharedStorage`, `mouseRecordsMatchSearch`, `mouseRecordsMatchSearchAtLargeDistances`; four opt-in benchmarks | Memory-write-function aliases (word and long writes equal ordered byte writes, across boundaries, without disturbing copies of memory; batched execution equals stepwise); the mouse record chosen for a movement equals an exhaustive search. |
| `EventCounterTests.swift` | `eventCounterLatchesWrapsAndMirrors`, `eventCounterCopiesAndResetPreserveLatchSemantics`; opt-in benchmark | The event counter of 3.5. |
| `InputQueueTests.swift` | `queuedInputPreservesOrderAndBackpressure`, `queuedInputResetDiscardsPartiallyConsumedBacklog`; opt-in benchmark | The input queue of 3.8.2. |
| `InterruptPriorityTests.swift` | `interruptPriorityMatchesOrderedRules`; opt-in benchmark | The CPU level for every interrupt status against the ordered rules of 3.4. |
| `ROMChecksumTests.swift` | `screenROMChecksumMatchesIndependentCRC`; opt-in benchmark | The ROM checksum after the screen patch (3.9.2) against zlib's CRC-32. |
| `BoardFactsTests.swift` | `machineTypeNamesTheBoardItsModuleDescribes`, `busIsBuiltFromTheBoardsFacts`, `nextBusAnswersOnlyWhereTheBoardHasIt`, `memoryWriteFunctionsOnlyWhereTheBoardBlends`, `colourRegistersAnswerOnlyOnTheStations`, `pictureConversionsAreTheBoards` | For each of the four boards, every fact of its `BoardFacts` (NeXTcube, NeXTstation) as the guest finds it on the bus: memory sizes, the video address and window, SCR1, SCR2 after reset, the forced mask bits, the floppy identity bytes, the interface chip and slot registers, the NeXTdimension's need of a slot, the write-function aliases, the colour registers; and that the machine's picture conversions are the board modules'. |
| `SchedulingTests.swift` | `scheduledSCSIAdvanceMatchesIndividualTicks`; opt-in benchmark | `BusTiming.advance` equals the same number of single ticks, with and without a SCSI transfer, on both kinds of board (3.3). |

### 5.2 The application's tests
Most of the machine's behaviour is pinned through `NeXTBus` and `NeXTMachine` by the
application's tests in `Tests/MacXTTests`, which import this module with `@testable`. They
are surveyed in Part 9 of the repository's top-level `CLEANROOM_SPEC.md`.
