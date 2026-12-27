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
  right sections. Their scope of evidence was the application's: the sources at MacXT HEAD
  4bc92e2, re-verified at 1f53b49.
- **These sections have since been written again from the code** (MacXT d6eb5a7), because
  the code had moved away from them: 2.1, 3.1, 3.2.1, 3.2.3 (step 5 on), 3.2.4 (step 5),
  3.2.5, 3.3, 3.4.1, 3.4.2, 3.4.6, 3.4.8–3.4.10, 3.5, 3.8.1 and 3.8.4 (and the 68030 text
  and the DSP's clock in 3.7). `ClockAndBatchTests.swift` pins the clock and the
  device-access rule. The rest of Parts 2–4
  has not been re-derived; where a later check found it differing from the code, the
  difference is in the list below.

Where a piece of the machine has since become a module with a specification of its own, that
specification governs and the text here is kept as the record it was written from:

| Text here | Now governed by |
|---|---|
| 3.6 SCC glue | `../MacXTBoard/NeXTSerial/CLEANROOM_SPEC.md` (`SerialPorts`) |
| 3.7 DSPBoard | `../MacXTBoard/NeXTDSP/CLEANROOM_SPEC.md` |
| NBIC control, ID and slot registers in 3.2.3 (steps 8–9), 3.2.4 (steps 6–7) and 3.2.5 | `../MacXTBoard/NeXTInterfaceChip/CLEANROOM_SPEC.md` |
| The floppy controller, with a drive or without, in 3.4.10, 3.5.2 (step 1) and 3.5.3 (step 1) | `Packages/MacXTChips/Floppy/CLEANROOM_SPEC.md` |
| 3.9 Larger screens | Still this text; the code is `HDScreen` in `Packages/MacXTPlus/GuestPatches`, reached through `LargerScreen.swift` |
| `ScreenSize` | `Packages/MacXTHost/GuestScreen/CLEANROOM_SPEC.md` |
| What differs between the four boards — memory sizes, the video address and window, row pitch, whether the write-function aliases exist, the absent-space rule (3.2.1 steps 3, 5–7; 3.2.2); SCR1, the SCR2 reset value, the KMS revision, the retrace source (3.4.1, 3.4.2, 3.4.8) | The values: `../MacXTBoard/NeXTcube/CLEANROOM_SPEC.md` and `../MacXTBoard/NeXTstation/CLEANROOM_SPEC.md`; the type that carries them: `../MacXTBoard/NeXTBoardFacts/CLEANROOM_SPEC.md` |
| The NeXTdimension seam: which host addresses are the board's, which of them are registers and which the slot's chip, byte access to them and what a refusal is (3.2.3 step 4, 3.2.4 step 4, the word and long rules after them); how far the i860 runs for the host's instructions, the batch limit and what counts as rest (3.8.5); why a machine cannot take the board (3.2.1 step 3) and why it stops when the board's kernel refuses a screen (3.8.5) | `Packages/MacXTDimension/NeXTdimension/CLEANROOM_SPEC.md`, 3.14–3.16: `DimensionBoard.address(forHost:)`, `isRegister`, `isSlotChip`, `hostByte`, `setHostByte`; `DimensionPace`; `Dimension.fitted`, `DimensionUnfit`. The machine keeps its own part: `needsAttention`, `dimensionIdle`, `memoryWrites`, `NeXTBusError`, and the texts of `needsCube` and `dimensionScreenUnsupported` |
| Where the colour registers answer (3.5.1) | `../MacXTBoard/NeXTstation/CLEANROOM_SPEC.md`, 3.2 |
| The pixel formats and their conversion to RGBA (3.2.7) | NeXTcube 3.3 (2-bit gray), NeXTstation 3.3 (12-bit colour); the row pitch and the choice between them are still this text |

What was found to differ when the code was moved, and what became of it:

1. **The clock.** The text gave the board clock as 25 MHz, 33 on turbo boards. The code runs
   50 MHz, 66 on turbo boards, and a board that is not a turbo at 25 MHz while its boot ROM
   executes. Now 3.1, 3.2.1 and 3.8.4 step 1.
2. **Device access inside a batch.** The text had a device access throw `DeviceTimeStale` so
   that the machine ran the instruction again alone. There is no such error: the bus brings
   device time up to the instruction making the access, and the batch ends after it. Now
   3.2.3 step 5, 3.2.5 and 3.8.4.
3. **68030 boards.** The text described 68030 variants in several places. The code builds
   68040 boards only and refuses every other processor (`MachineError.needs68040`;
   `CPUModel` has the one case). The variants are gone from 2.1, 3.2, 3.4, 3.5 and 3.7
   (3.7 now points to NeXTDSP's own specification).
4. **Optical registers.** The text said they read 0. The board holds an `OpticalController`
   (`../MacXTBoard/NeXTOpticalController`) and passes reads, writes, reset and the
   moving of its block to it. Now 3.3, 3.4.1, 3.4.10 and 3.5 (written again in December 2026
   with that module: its specification, Part 4, has the evidence).
5. **Written since, as new sections** (3.10 is the application's and stays in the top-level
   document, so they begin at 3.11): the write counters and epoch of main memory and
   `codeVersion(at:)` for compiled code (3.11); guest loops run as host code (3.12); the
   transform applied to every disk read, the board speed the kernel reports, and the SSD
   kernel patch hook (3.13).
6. **The glue registers were re-derived in December 2026**: the interrupt levels, the two
   system control registers and the slot ID register, the event counter, brightness, the
   NeXTstation Color's video command, BMAP byte $34, the turbo boards' read of the Ethernet
   saved limit, the retrace's first time and the floppy block's offsets 3 and 6 (3.4.1–3.4.3,
   3.4.6, 3.4.8, 3.4.10, 3.5). Each rule there now says what it rests on: NeXT's own headers,
   the tables of the ROMs' monitor, the ROM's own tests, or a measurement of Part 6.
7. **Still not in the text:** compiled blocks (`NeXTMachine.blocks`; the cache is the `M68K`
   package's, the machine only passes it to the processor); the PV disk at $40000000 (the
   bus's side is specified in `Packages/MacXTPlus/PVBlock/CLEANROOM_SPEC.md`, 3.8); the boot
   command, boot drive and clock-RAM accessors (2.4 lists them).

Register addresses come from NetBSD `sys/arch/next68k/include/cpu.h` as the sources state;
register *behaviour* not documented there was fitted to what the NeXT ROMs, NeXTSTEP 3.3 and
OPENSTEP 4.2 read back, and is marked **[compat]**. In the sections re-derived in December
2026 a rule carries its basis instead: **[NeXT]** one of NeXT's own headers or the ROM
monitor's tables (6.1), **[ROM test]** the ROM's code for a power-on test (6.4),
**[measured]** a section of Part 6, **[assumed]** where none of these settles it. Guest-binary byte patterns that the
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
| `Sources/MacXTMachine/NeXTBus.swift` | 248 | `NeXTBus` (conforms to `M68KBus`): what it is made of, construction, main memory and its change counts. | 3.2.1, 3.11 |
| `Sources/MacXTMachine/BusAccess.swift` | 225 | The processor's reads and writes: where an address lies, and one path for all widths. | 3.2.2–3.2.4 |
| `Sources/MacXTMachine/DeviceAccess.swift` | 234 | Accesses to the board's devices, the interface chip, the PV disk and the NeXTdimension's slot. | 3.2.3–3.2.5 |
| `Sources/MacXTMachine/BusTime.swift` | 119 | Clocks, device time following a batch, reset of the devices. | 3.1, 3.2.5 |
| `Sources/MacXTMachine/BusHost.swift` | 153 | The host's side of the devices; the picture. | 3.2.6, 3.2.7 |
| `Sources/MacXTMachine/BusMemory.swift` | 123 | Static helpers: undecoded window, BMAP mirror fold, absent-space rule, memory-write-function aliases and truth tables, and the way to the boards' video → RGBA conversions (NeXTcube, NeXTstation). | 3.2.2 |
| `Sources/MacXTMachine/BusTiming.swift` | 130 | Device time per instruction: SCSI bursts, microsecond ticks, the optical block store, Ethernet's turns, the calm between them. | 3.3 |
| `Sources/MacXTMachine/BoardRegisters.swift` | 491 | Board state: every on-board device, interrupt status and mask and the level encoder, SCR1 and SCR2, BMAP, event counter, retrace, device-time hooks, reset. | 3.4 |
| `Sources/MacXTMachine/BoardRegisterIO.swift` | 297 | Byte read and write decode of the board register space. | 3.5 |
| `Sources/MacXTMachine/NeXTMachine.swift` | 139 | `NeXTMachine`: processor and bus, construction and reset, media changes. | 3.8.1, 3.8.3 |
| `Sources/MacXTMachine/RunLoop.swift` | 239 | The batched run loop, looking at the guest between batches, the NeXTdimension's pace, the stepwise reference. | 3.8.4, 3.8.5 |
| `Sources/MacXTMachine/WaitLoop.swift` | 108 | Wait loops found and passed over. | 3.8.7 |
| `Sources/MacXTMachine/HostInput.swift` | 161 | Input queueing and mouse acceleration compensation. | 3.8.2 |
| `Sources/MacXTMachine/ShutdownWatch.swift` | 65 | Shutdown detection. | 3.8.6 |
| `Sources/MacXTMachine/MachineAccess.swift` | 127 | The rest of `NeXTMachine`'s public interface: what the app reads and sets without reaching the bus. | 2.4 |
| `Sources/MacXTMachine/LargerScreen.swift` | 32 | `NeXTBus`'s entry points into GuestPatches' `HDScreen`. Was `ScreenSize.swift`. | 3.9, 3.13 |
| `Sources/MacXTMachine/ProcessorName.swift` | 62 | `NeXTBus`'s entry point into GuestPatches' `ProcessorName`. | 3.13; GuestPatches `CLEANROOM_SPEC.md`, Part 10 |
| `Sources/MacXTMachine/RAMSnapshot.swift` | 31 | Which pages have changed since a guest patch last searched them. | 3.11, 3.13 |
| `Sources/MacXTMachine/BoardClock.swift` | 21 | `NeXTBus`'s entry point into GuestPatches' `BoardClock`. | 3.13; GuestPatches `CLEANROOM_SPEC.md`, Part 3 |
| `Sources/MacXTMachine/SSDKernelPatch.swift` | 15 | The machine's side of GuestPatches' `SSDKernelPatch`: main memory and whether a PV disk is attached. | 3.13; GuestPatches `CLEANROOM_SPEC.md`, Part 8 |
| `Sources/MacXTMachine/RAMPages.swift` | 30 | Write counters for main memory, one per 4 KB page, for code compiled from it. | 3.11 |
| `Sources/MacXTMachine/HostRoutines.swift` | 142 | Two guest loops run as host code. | 3.12 |
| `Tests/MacXTMachineTests/*.swift` | 10 files, 1097 lines | Swift Testing; see Part 5. | — |

---

## Part 2 — Types and interfaces (Part A; module-internal, names must match for the tests)

### 2.1 `Processor.swift`
- `enum CPUModel: String, Identifiable, Codable, Sendable, CaseIterable` — one case,
  `m68040` = "68040"; `id` = the raw value; `allCases` = [m68040]. No other name makes a
  model: "68000", "68020", "68030", "68060" and "" give nil, and a saved setup naming one
  does not decode as a `CPUModel`.
- `struct Processor` — `var m68040: MC68040` (the `M68K` package's core); `init(_ model:)`
  (precondition: 68040, message "MacXT supports only the 68040."); `programCounter`;
  `isStopped`; `registerSnapshot` = `Registers` (D0–D7, A0–A7 with A7 the current stack
  pointer, SR); `reset(memory:)`; `step(memory:) -> UInt32` (one instruction; returns the
  new PC, discardable); `run(memory:instructions:executed:routines:blocks:)` (a batch:
  `routines` true offers each instruction to `HostRoutines` first, 3.12; `blocks` is the
  compiled-code cache or nil; `executed` is raised by the instructions done, also when it
  throws); `interrupt(level:memory:) -> Bool` — each forwards to the 68040 core with the
  `NeXTBus` as its bus.

### 2.2 `MachineTypes.swift`
- `enum MachineType: String` — cube "NeXTcube", colorStation "NeXTstation Color",
  cubeTurbo "NeXTcube Turbo", colorStationTurbo "NeXTstation Turbo Color"; `isColor`,
  `isTurbo`; `init(color:turbo:)`.
- `struct NeXTBusError: M68KAccessFault, Equatable` — `address`, `write`; fault address
  and direction for the core.
- `enum MachineError: Error, Equatable, CustomStringConvertible` with exact messages:

| Case | Description |
|---|---|
| `invalidROM(n)` | "Expected a 64 or 128 KiB ROM; received n bytes." |
| `needs68040` | "MacXT supports only 68040 machines." |
| `screenUnsupported` | "Another screen size needs a 68040 and a ROM that describes the screen as Rev 2.5 v66 and Rev 3.3 v74 do." (Thrown when the ROM does not; every machine has a 68040.) |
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
| `public func key(_ keycode: UInt8, modifiers: UInt8 = 0, down: Bool)`, `mouseMove(dx:dy:)`, `mouseMoveAlone(dx:dy:)`, `mouseButton(left:down:)` | 3.8.2. |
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
The processor core is untimed. Device time is counted in clocks, and every instruction is
worth `clocksPerInstruction` = 4 of them. **[compat]**

- `cpuFrequencyMHz(turbo:)`: the clock MacXT runs a board at — 66 on a turbo board, 50 on the
  others. The real boards ran 33 and 25 MHz; device time stays real time, so the guest gets
  twice the instructions in a microsecond. **[compat]**
- `romCPUFrequencyMHz(turbo:)`: the clock while the boot ROM runs — 66 on a turbo board, 25
  on the others. **[compat]** (The Rev 2.5 v66 ROM's self test times its timer against the
  processor: its delay(1000) must take 899–1100 µs, and it fails with error c3 above 25 MHz.
  The turbo ROM passes at the full clock.)
- `baseCPUFrequencyMHz`: the clock device time is counted with now, which is the number of
  clocks in a microsecond. `useCPUClock(inROM:)` sets it to `romCPUFrequencyMHz` (true) or
  `cpuFrequencyMHz` (false). A new bus has the full clock; the machine sets the ROM's clock
  when it is made and at reset, and then follows where the processor is (3.8.4 step 1).
- `instructionsPerSecond` = `cpuFrequencyMHz` × 10^6 / 4: the full clock's, whatever clock is
  in use.
- `instructions(forMicroseconds: µs, turbo:)` (static) = ⌈µs × `cpuFrequencyMHz(turbo)` / 4⌉;
  `instructions(forMicroseconds: µs)` (of a bus) = ⌈µs × `baseCPUFrequencyMHz` / 4⌉.
- The board's real speed (25 or 33) is its `BoardFacts.boardMHz`; it is used only for what
  the kernel is made to report (3.13).

### 3.2 NeXTBus

#### 3.2.1 Construction
`init(rom: Data, model = .m68040, machine = .cube, turbo = false, screen = .standard,
scsiTargets: [Int: SCSITarget] = [:], dimensionROM: Data? = nil, dimensionScreen = .standard,
floppyDrive = false) throws`:
1. The board is `MachineType(color: machine.isColor, turbo: turbo OR machine.isTurbo)`, and
   its `BoardFacts` come from its module (NeXTcube, NeXTstation); colour and turbo below are
   the facts'.
2. ROM must be exactly 65,536 or 131,072 bytes, else `invalidROM(n)`. The model must be the
   68040, else `needs68040`.
3. With a NeXTdimension ROM: `Dimension.fitted(rom:, screen: dimensionScreen, hasSlots:)`
   with the board facts' `hasNextBusSlots` (the board's module decides: a machine without
   NextBus slots gets `DimensionUnfit`, reported as `needsCube`).
4. The transform of every disk read (3.13 item 1) is made and given to each SCSI target.
5. ROM image: the ROM followed by zeros to 128 KiB.
6. RAM: the facts' `mainMemoryBytes`, zeroed (64 MiB NeXTcube, 32 MiB NeXTstation Color,
   128 MiB the two turbo boards), with its change counters (3.11).
7. Standard screen: ROM = image; video = the facts' `videoMemoryBytes` (256 KiB monochrome,
   2 MiB colour), zeroed. Otherwise ROM = the `describingScreen` patch (3.9; a ROM it does
   not know: `screenUnsupported`) and video = `videoMemoryBytes(screen, color, turbo)`.
8. videoMask = video size − 1. Video window: from the facts' `videoAddress`, as long as the
   video memory. Memory-write
   functions where the facts say `blendsWrites`; NextBus slot space and the interface chip in
   board space as the facts say (3.2.2). The device space is shown a second time a megabyte
   up (the mirror fold) on every board.
9. Device time (3.3) with the full clock `cpuFrequencyMHz`. Board registers (3.4) built with
   colour, turbo, screen, the (patched) ROM, the SCSI targets and the floppy flag.

Constants: ramBase $04000000; videoBase $0B000000; videoWidth 1120; videoHeight 832;
videoStride 288 bytes; colorVideoStride 1152 pixels. `rowPixels` = 1152 for a standard
non-turbo screen, else the screen width.

#### 3.2.2 Address helpers (`BusMemory`)
- Mirror fold: on 68040 boards an address in $02100000–$0211FFFF becomes address −
  $00100000; otherwise unchanged.
- Undecoded window **[compat]**: on 68040 boards, $02200000–$0221FFFF reads 0 and writes are
  dropped (the ROM probes $02200000; NeXTSTEP writes $02210000–3). Checked last, only
  after everything else failed to decode.
- NextBus decode (`InterfaceChip.isNextBus`, `slotRegister`; NeXTInterfaceChip
  specification, 3.2): outside ≥ $F0000000 and $20000000–$7FFFFFFF → not NextBus. Inside:
  $F0FFFFE8–$F0FFFFFF → the CPU board's chip, register = address AND $1F; otherwise NextBus
  space where nothing answers (bus error).
- Memory-write-function aliases (non-turbo monochrome only): $10000000–$1FFFFFFF → target
  ramBase OR (address AND $03FFFFFF), function (address >> 26) AND 3;
  $0C000000–$0FFFFFFF with (address AND $FFFFFF) < video size → target videoBase OR
  (address AND videoMask), function (address >> 24) AND 3. The eight bases are NeXT's
  `P_WF4VIDEO` … `P_WF1VIDEO` and `P_WF4MEM` … `P_WF1MEM` **[NeXT, 6.9]**.
- Combined byte (function f, the byte in memory a, the byte written b), applied to each of
  the four 2-bit pixels (0 white, 3 black) independently with integer division **[NeXT, 6.9]**:

  | f | Video, main memory | NeXT's name and note | Level left |
  |---|---|---|---|
  | 0 | $0C000000, $10000000 | WF4, "A+B-AB" | 3 − ((3 − a)·(3 − b) + 1) / 3 |
  | 1 | $0D000000, $14000000 | WF3, "(1-A)B" | (a·(3 − b) + 1) / 3 |
  | 2 | $0E000000, $18000000 | WF2, "ceil(A+B)" | min(3, a + b) |
  | 3 | $0F000000, $1C000000 | WF1, "AB" | a·b / 3 |

  A is what is written and B what memory holds, each a level over 3. **[assumed]**: that the
  board leaves the levels NeXT's software leaves for the same four (6.9); and for f 3, that
  the software's fourth routine, the one no note of the header names by its form, is "AB".
  (Until 24 December 2026 the four stood in the opposite order, and the product of f 3 went
  to the nearest level, 1·2 giving 1 where it now gives 0. Neither had a source.)
- Absent space: only for colour or turbo machines, and never inside
  $02000000–$0201FFFF: colour → absent (bus error); turbo → absent unless it is NextBus
  space.

#### 3.2.3 Byte read (address A)
In order:
1. A < $20000 → ROM[A]. $01000000–$0101FFFF → ROM[A − $01000000].
2. RAM range → RAM. Video window → video[A AND mask].
3. Write-function alias → bus error **[assumed]**. NeXT's header calls each of the eight a
   write function and says nothing of a read (6.9); no document that does was found
   (searched 24 December 2026: the Developer disc, the kernel, the WindowServer, the three
   ROMs, NetBSD). No ROM or system was seen to read through one (the NeXTcube under
   NeXTSTEP 3.3 and OPENSTEP 4.2: 6.9), and MacXT2, which has no such addresses, answers a
   bus error there.
4. NeXTdimension present and `DimensionBoard.address(forHost: A)` not nil (board space,
   A >> 28 = 2 → board address A OR $F0000000; slot space, top byte $F2 → A OR $0F000000):
   if `isRegister` (board address ≥ $FF000000) set needsAttention; then the board's
   `hostByte` (≥ $FFFFFFE8 the slot's chip, else the board's byte read; with no board there
   is a bus error, with one every byte answers).
5. With a PV disk attached and A in $40000000–$4000003F: a device access begins (3.2.5) and
   the answer is the addressed byte of the aligned register, most significant first
   (`Packages/MacXTPlus/PVBlock/CLEANROOM_SPEC.md` 3.8).
6. A device access begins (3.2.5). D := mirror fold of A. Board contains D → board read (3.5).
7. Absent → bus error.
8. $02020000–$02020007 (`InterfaceChip.boardRegister`) → the chip's byte on the board's
   bus: the Control register's; for the ID register nothing answers (bus error).
9. NextBus: the chip's register → `slotByte` (NeXTInterfaceChip specification, 3.2); no
   register → bus error.
10. Undecoded window → 0. Else halt `unmapped(A, read)`.

Word/long reads: fast paths when wholly inside RAM, or inside video (offset + size ≤
video size); NeXTdimension non-register addresses go to the board's word/long read (nil
→ bus error). A long read at a 32-bit DMA register (3.4.6) begins a device access and
returns the register as it is after that. Everything else is composed of two words / two
bytes, most significant first.

The implementation asks this once for an access of any width: main memory first, then the
*place* the address lies in (device, video, ROM, main memory's window, write function, slot, PV
disk; no two overlap), which takes the access whole or not at all; what is not taken is made in
halves, the upper first, each with a place of its own. So an error is that of the first byte
nobody answers, and a write that fails there has made what came before.

#### 3.2.4 Byte write
1. ROM ranges → halt `readOnly(A)`.
2. RAM → store, memoryWrites += 1. Video → store, memoryWrites += 1, videoWrites += 1.
3. Alias → read target byte, store the combined byte at the target (counts as a RAM or
   video write).
4. NeXTdimension: if the bus flagged the board idle, set needsAttention and clear the
   flag; needsAttention for a register as for reads; the board's `setHostByte` (the
   board takes every byte); memoryWrites += 1.
5. A device access begins (3.2.5); D := fold. Board contains D → board write (3.5).
6. Absent → bus error. $02020000–$02020007 → the chip's `setBoardByte` (Control or ID).
7. NextBus: the chip's register → `setSlotByte` (only the mask's bit can be written); no
   register → bus error.
8. Undecoded window → dropped. Else halt `unmapped(A, write)`.

Word write: RAM/video fast path; NeXTdimension non-register → idle check, board word write
(nil → bus error), memoryWrites += 1; else two byte writes. Long write: RAM/video fast path;
NeXTdimension as word; else, with a PV disk attached, a long at a multiple of 4 in
$40000000–$4000003F begins a device access and goes to the disk's register with main memory
(PVBlock 3.8; a read command that moved bytes counts as one memory write); else D := fold;
if D in $02000000–$022FFFFF a device access begins; then in
order: 32-bit DMA register write; turbo ADB long write; $0200E004 → one KMS data command;
$0200F004 → printer data; otherwise two word writes.

#### 3.2.5 Device time inside a batch, and reset
The processor runs batches of instructions without device time moving (3.8.4); the bus
keeps what a device sees the same as if every instruction were followed by its own tick.
- `needsAttention`: set by every device access (and by the NeXTdimension cases above); the
  68040 core ends its batch after the instruction that set it. The machine clears it before
  a step or a batch.
- `deviceTimeExact`: true except while a batch runs. The machine clears it before the batch
  and sets it after.
- `runProgress(n)`: the core tells the bus, before each instruction of a batch, that n of
  the batch's instructions are done. The bus remembers n.
- **A device access begins** (every access that is not ROM, main memory, video memory, an
  alias of them or the NeXTdimension): if device time is not exact, first
  `advance(instructions:)` by the instructions done in the batch that device time has not
  yet passed (n less what an earlier access in this batch already passed), remember that
  it has passed n, and device time is exact again. Then needsAttention := true. So the
  access sees the devices exactly as it would one instruction at a time, and the
  instruction making it is the batch's last. Nothing is thrown and no instruction is run
  twice.
- **Registers read without side effects are the exception**: the event counter's four bytes
  ($0201A000), the interrupt status and mask ($02007000–3, $02007800–3), the
  keyboard/mouse/sound chip's three status bytes ($0200E000–2; not its data word at
  $0200E008–B, whose reading acknowledges its interrupt), system control register 2
  ($0200D000–3, stored bytes), the optical controller's 23 registers ($02012000–16, stored
  bytes), the hardclock timer's two count bytes ($02016000–1; not its control byte at
  $02016004, whose reading takes back its interrupt) and, on the boards that are not
  turbo, the BMAP chip's 64 bytes ($020C0000, also with bit 31 set), each in either copy of
  device space. Reading one changes no device (the event counter only its own latch, 3.5.2
  item 4); what it answers depends on device state, which changes only with device time or
  with a device access that changes something. A read of one brings device time forward
  exactly as above but leaves device time marked not exact and does not set needsAttention:
  the batch runs on, and a later device access in the same batch catches up from the
  instruction of this read. The batch was planned short of every device deadline (3.3), so
  nothing a later instruction of it sees has changed. A word or a long whose
  first and last byte are both such registers brings device time forward once and then reads
  its bytes in order. Every byte so read adds 1 to
  `sideEffectFreeDeviceReads`; the run loop (3.8.4, 3.8.7) counts a turn or a look in
  which it changed as one that made a device access, so a loop that polls one of these
  registers is never taken for an idle loop. Measured (NeXTSTEP 3.3, 600 million
  instructions, before the rule): 4.68 million event-counter reads (four bytes each, 78% of
  all device accesses), 200,000 keyboard-chip status reads, 64,600 BMAP and 28,200 interrupt
  status long reads, each of which ended a batch; after those, about 65,500 reads each of the
  optical status byte ($02012004) and the two hardclock count bytes, and 22,900 long reads of
  system control register 2. With the rule the registers, picture and disk image at the end
  are the same on the four boards and with OPENSTEP 4.2.
- `catchUp(instructions: count)` (the machine, after a batch of `count`): owed := count less
  what was already passed inside the batch; forget both batch numbers. Without a reset
  owed: advance owed. With one: advance owed − 1, reset the devices, advance 1 (the RESET
  instruction was the batch's last, and the devices are reset before its own time passes).
- `resetDevices()`: if device time is not exact, owe the reset (flag + needsAttention); else
  board reset (3.4.10), PV disk reset if there is one, and a new interface chip (control,
  ID and mask 0).
- After `tick()` and `advance(instructions:)`: main memory's epoch moves if DMA wrote
  memory (3.11).
- `tick()`, `quietInstructionCount()`, `advance(instructions:)` delegate to `BusTiming`.
- `syncSlotInterrupt()`: board remote interrupt := NeXTdimension host interrupt (if any).
- `dimensionIdle`: set by the machine from the i860's idle state (3.8.5). The first host write to
  an idle board calls the board's `hostWillWrite()` before it is made, then sets needsAttention
  and clears `dimensionIdle`.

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
State: clocks now, when the next microsecond is owed and the Ethernet chip is next to be
attended to without the guest's doing (both 0), and
the *calm*: instructions known to need nothing but the clock, 0 when that is not known;
`baseCPUFrequencyMHz` (3.1), which may be changed while it runs.
Per tick (k = clocksPerInstruction = 4, base = baseCPUFrequencyMHz):
1. calm := 0. SCSI: if the SCSI path is busy (not `scsiQuiet`): one SCSI DMA burst (3.4.7). So
   a busy SCSI path has one burst an instruction, never two. **[compat]** (two bursts without a
   guest instruction between them stall NeXTSTEP 3.3's SCSI driver).
2. now += k. While now ≥ microsecond due: due += base; board microsecond (3.4.8); then, if
   active: sound output microsecond, DSP microsecond, SCC DMA microsecond; if the floppy
   controller's event is due, the floppy event.
3. Optical: if the optical controller wants service (`OpticalController.wantsService`: a
   command of its block store waits, and the command or a register of the optical DMA
   channel was written since it was last served): `OpticalController.service` with the DMA
   controller and main memory. There is no time of its own: a block moves at the first tick
   after the channel allows it.
4. Ethernet: if the guest has started a transfer (`takeEthernetStart()`) or now ≥ Ethernet due:
   the chip is attended to (`attendEthernet`); due := now + returned µs × base. There is no
   round by the clock: MB8795Ethernet 3.8.

`instructionsUntilNextDeviceDeadline(outlook)`: how many instructions may pass with nothing
owed but whole microseconds. 0 with SCSI busy or the optical controller wanting service. Else
until := min(Ethernet due, microsecond due + (outlook.quietMicroseconds − 1) × base), ticks :=
⌈(until − now) / k⌉, result = max(1, ticks) − 1. It is given the board's `outlook`
(quietMicroseconds, SCSI quiet, optical controller wanting service; quietMicroseconds is 1
while SCSI is busy), never the board: a board passed by value, or asked through a non-mutating
member from inside the bus, is copied whole (1.4 KB). `outlook` is `mutating` for that reason
only; it changes nothing.

`calmInstructions(board)`: the calm, asked of the devices as above only if it is 0.
**Why it may be remembered:** every deadline is a point in time, so after q calm
instructions the devices would answer the calm less q. That holds until a tick, or until
something else changes the board; whoever does that calls `disturb()` (calm := 0). In
`NeXTBus` those are: a device access that is not one of the reads without side effects
(3.2.5; after device time was brought forward, before the access), the devices' reset, a
change of clock, and the host's accessors that change a device with a deadline or its input
(key, mouse, SCSI target, network and its speed, floppy, interrupt status, DSP fast paths).
The slot's interrupt line, the clock chip's seconds and RAM and the sound sink move no deadline.

`advance(n)`: loop while left > 0: q := min(left, calm); if q > 0: calm −= q; now += q·k; if
now ≥ microsecond due: crossed := (now − due) / base + 1, due += crossed × base,
`board.pass(quietMicroseconds: crossed)`; left −= q. Then if left > 0, one full tick. The
result must equal n single ticks. `passCalmly(n)` is its first turn alone, for n ≤ calm: the
usual case of a guest polling the microsecond clock inside a batch.

### 3.4 BoardRegisters

#### 3.4.1 Contents
Colour and turbo (asked by the decode on every access) and the board's `BoardFacts`; BMAP
(64 bytes); memory timing (5 bytes at $02006010); brightness (1 byte at $02010000); the
NeXTstation Color's video command byte and two memory-controller timing bytes; SCR2
(4 bytes); the event counter's latch (20 bits);
twisted-pair selection; interrupt status and mask; a count of SCSI services; device
microseconds and the next retrace.
Devices: optical controller; hardclock; RTC (`RTCSerial`, its RAM the start image for the
facts' `memoryCode`: Clock specification, 3.2); KMS; serial ports (3.6); DMA controller; ESP (NCR 53C90A, with the SCSI targets);
Ethernet; printer; TMC (turbo memory controller; station = colour; `displaySize` = screen
size unless standard); ADB; Bt463 RAMDAC; DSP board (3.7; made with turbo and
`cpuFrequencyMHz`); the floppy controller (`Floppy`), made with a drive when the machine has
a floppy drive and with none otherwise.
At construction: DMA and Ethernet told turbo; KMS revision from the facts; Ethernet reset;
SCR2 := the facts' reset value; DSP memory switch from SCR2 byte 3.

The interrupt mask is a plain 32-bit register on every board: it reads back what was written.
Evidence (December 2026, ROM 3.3 v74 with NeXTSTEP 3.3 and OPENSTEP 4.2 on both turbo boards):
the turbo kernel writes the bits it wants itself ($FDC1F78F was seen under NeXTSTEP 3.3); with a
plain register the 600-million-instruction starts end with the same registers and picture as
with twelve of its bits always set and read as 0 (what MacXT did before), and a start with the network serves the same NetInfo calls.

The interrupt status is the devices': they set and clear its bits, and a write to it by the
guest changes nothing. No guest writes it [measured, 6.2].

#### 3.4.2 SCR1, SCR2 and the slot ID register
The fields of the two system control registers are named by the ROMs' own monitor [NeXT, 6.1].

- **SCR1** (long, $0200C000, read only) = the facts' `systemControl1`; the values and what
  each rests on are in the NeXTcube and NeXTstation specifications.
- **SCR2** (long, $0200D000) after a reset = the facts' `scr2Reset`. The bits the machine acts
  on, by the monitor's names: "softint1", "softint2" (bits 24, 25), "rpi" (26), "timeripl7"
  (15), "rtdata", "rtclk", "rtce" (10, 9, 8), and the DSP's (3.7). The rest is stored.
- **Slot ID** (long, $0200C800, read only) = 0 on every board: the board's slot in its most
  significant four bits, slot 0. [measured, 6.3: the non-turbo ROM reads it once and prints
  "Backplane slot #0"; with 2 there it does not start. The turbo ROM and kernels never read
  it; the earlier code gave them a copy of SCR1 there.]

#### 3.4.3 Interrupt level (pending = status AND (mask OR $00020000)) [NeXT]

The serial controller's bit 17 reaches level 5 regardless of the mask register. This follows
MacXT_pre2's interrupt controller and its documented NeXTSTEP 3.3 kernel observations.

The 128 KiB ROM repeats throughout $00000000–$01FFFFFF, including reads crossing a ROM
image boundary; this follows MacXT_pre2's motherboard decode. These publication corrections
supersede narrower ROM windows or fully masked serial interrupt descriptions elsewhere here.
NeXT's `m68k/intr.h` gives the status word as seven fields, one a level, from its most
significant bit down: 2 bits of level 7, 12 of level 6, 3 of level 5, 1 of level 4, 12 of
level 3, 1 of level 2, 1 of level 1 (`I_IPL7_BASE 0`, `I_IPL7_BITS 2` … `I_IPL1_BASE 31`,
`I_IPL1_BITS 1`). The level is that of the most significant pending bit; 0 with none.
One exception: with SCR2's "timeripl7" set, a pending system timer (`I_TIMER`, bit 29) is
level 7. The bit's name is the ROM's; no guest sets it in any run [6.2], so the rule rests on
the name alone.
Named bits (intr.h and the monitor's table agree): remote (NextBus) interrupt $00010000
(`I_REMOTE`, level 5); DSP $4000 (`I_DSP`, level 4); the NeXTstation Color's video $2000
(`I_C16_VIDEO`); floppy $80; SCC $00020000. (Bit 6, $40, which the monitor's table calls "dsp"
on the boards that are not turbo and intr.h spare, is not raised: NeXTDSP specification, 4.3.)

#### 3.4.4 DSP interrupts
After any DSP-affecting access: $4000 is set or cleared as `DSPBoard.interruptsCPU(SCR2,
BMAP[$0C])` answers (NeXTDSP specification, 3.4).

#### 3.4.5 Turbo ADB, KMS and printer long writes
ADB long write: only turbo, a register of the ADB controller (`ADB.register`), aligned →
`ADB.writeLong` (a control bit no guest sets halts; NeXTADB specification, 3.2). The KMS data
long ($0200E004) and the printer data long ($0200F004) go to those packages.

#### 3.4.6 DMA register access
- 32-bit read: on a turbo board the long at $02004050 → the Ethernet receive channel's saved
  limit [measured, 6.2: the turbo kernels read it there and at no repeat of it]; else the DMA
  package's register decode → its long.
- 32-bit write: DMA register decode → DMA long write; after one to a register of the disk
  channel (`DMAController.Channel.disk`) the optical controller is told (`channelChanged`).
- There is no byte access to DMA registers.

#### 3.4.7 SCSI burst (`scsiIO`)
If the ESP was asked to flush (`takeFlushRequest`), the SCSI DMA channel is flushed to
memory. Then the channel has its turn: if the ESP has a transfer to the target executing
(`dmaSending`), the channel sends it bytes of memory (`dmaOut`), but only while the board's
DMA mode is on (`dmaEnabled`); otherwise the channel receives whatever bytes the ESP gives
(`dmaIn`) and writes a line when it has one (NeXTDMA specification, 3.5). Then the ESP is told the turn is over (`dmaPassed`), which
is where a transfer ends. `scsiQuiet` = ESP DMA idle AND SCSI channel idle. (The ESP's side
is `Packages/MacXTChips/SCSI/CLEANROOM_SPEC.md`, 3.9.)

#### 3.4.8 Microseconds
`advanceMicrosecond()`: microseconds += 1; every 1,000,000 → RTC advances a second.
Vertical retrace 68 times a second (every ⌊10^6/68⌋ µs, the first one period after a
reset; "the vertical blank rate is 68 hertz" is NeXT's documentation, 6.1), by the facts'
retrace source: memory controller (turbo boards) → TMC retrace; video DMA (NeXTcube) → DMA
video retrace; colour video (NeXTstation Color) → if the video command byte has
`C16_CMD_INTRENA` (bit 1): set $2000 [NeXT, 6.1; measured, 6.5]. Then ESP and hardclock
advance.
`quietMicroseconds` = µs until the earliest of: next retrace, next whole second, sound
output's next request (if active), next µs if DSP or SCC DMA active, the floppy
controller's deadline, hardclock deadline, ESP selection remaining; at least 1.
`pass(quietMicroseconds: n)`: microseconds += n; ESP and sound output pass n.
Active flags: sound output (KMS), DSP (`DSPBoard.isActive`), SCC DMA (SCC transmit request
and DMA SCC data ready; one byte per µs moved from memory to the transmitter), floppy event
due (the controller's deadline ≤ now), optical controller wanting service (`OpticalController.wantsService`).

#### 3.4.9 Ethernet
`takeEthernetStart()`: whether the DMA reports an Ethernet start or the chip a mode write;
clears both.
`attendEthernet`: the link is the chip's own answer for the twisted-pair selection
(`Ethernet.link(twistedPair:)`, MB8795Ethernet) → `Ethernet.attend` at the current
microsecond; returns the µs after which it is wanted again.

#### 3.4.10 Reset
Floppy controller reset; BMAP, memory timing, brightness zeroed;
optical controller reset; hardclock reset; SCR2 := reset value; RTC interface reset (battery
RAM kept); KMS, DMA reset; interrupt status := 0; SCC, ESP, printer reset; retrace due :=
now + one period; the video command byte := 0; TMC reset; fresh ADB; Ethernet reset; twisted pair
off; mask := 0; DSP board reset with SCR2 byte 3. Microseconds are not reset, and the event
counter goes on counting.

### 3.5 BoardRegisterIO (byte access)
Four entries: `readByte` and `writeByte` halt `unmapped(A, read/write)` for an address that
is no register; `readByteIfMapped` and `writeByteIfMapped` answer nil and false instead (the
bus uses these, 3.2.3–3.2.4, so that it decodes an address once).

#### 3.5.1 Which register an address is
The first of these that fits, in this order (D is the device address):

| # | Addresses | Register |
|---|---|---|
| 1 | $02014100–$02014108 | floppy register D − $02014100 (0–8) |
| 2 | $02008000–$02008007 (`DSPBoard.hostRegister`) | DSP host port |
| 3 | the printer's (`Printer.register`) | printer |
| 4 | the ESP's (`ESP.register`) | SCSI controller |
| 5 | the Ethernet chip's sixteen (`Ethernet.register(_:)`) | Ethernet |
| 6 | $0201A000–$0201A003 | event counter, byte D AND 3 |
| 7 | the hardclock's (`Hardclock.register`) | hardclock |
| 8 | $02012000–$02012016 (`OpticalController.register`) | optical controller, register D − $02012000 |
| 9 | turbo only: the ADB's (`ADB.register`) | ADB |
| 10 | turbo only: the memory controller's (`TMC.register`) | TMC |
| 11 | colour only: `StationBoard.colorRegister(at:turbo:)` (NeXTstation specification 3.2) | RAMDAC register, or colour video byte 0–2 |
| 12 | $0200E000–$0200E00B (`KMS.register`) | KMS |
| 13 | the serial ports' (`SerialPorts.contains`, 3.6) | SCC |
| 14 | $02010000 | brightness |
| 15 | $02006010–$02006014 | memory timing byte |
| 16 | $02007000–$02007003 | interrupt status, big-endian byte |
| 17 | $02007800–$02007803 | interrupt mask, big-endian byte |
| 18 | $0200D000–$0200D003 | SCR2 byte |
| 19 | $0200C000–$0200C003 | SCR1, big-endian byte |
| 20 | $0200C800–$0200C803 | slot ID, big-endian byte |
| 21 | not turbo: (D AND $7FFFFFFF) in $020C0000–$020C003F | BMAP byte (so also at $820C0000) |

Anything else is no register. The addresses of rows 6, 14–20 are NetBSD's
(`NEXT_P_EVENTC`, `NEXT_P_BRIGHTNESS`, `NEXT_P_MEMTIMING`, `NEXT_P_INTRSTAT`,
`NEXT_P_INTRMASK`, `NEXT_P_SCR2`, `NEXT_P_SCR1`, `NEXT_P_SID`); how far each reaches is
measured [6.2]: the guests use the four bytes of the event counter and no repeat of them, the
one byte of brightness, five bytes of memory timing. BMAP at $820C0000 as well: the
non-turbo kernels write its bytes $20–$2F there [6.2].

#### 3.5.2 Reads
1. Floppy: `Floppy.read` (Floppy specification, 3.2). Offsets 3 and 6 are no register of the
   controller and read 0: no guest reads them, with a disk or without, starting from the
   floppy disk or not [measured, 6.2]. (The earlier code gave each board two identity bytes
   there.)
2. DSP host port → `readHostPort`, then DSP interrupt update (3.4.4).
3. Printer; ESP; Ethernet (where the chip does not answer, a `NeXTBusError` for the address:
   the receive status of a turbo board on its other connector, MB8795Ethernet 3.4).
4. Event counter [ROM test, 6.4]: 20 bits of microseconds. Reading byte 0 latches the count
   (device microseconds AND $FFFFF) and gives 0; bytes 1, 2 and 3 give the latched count,
   most significant first.
5. Hardclock (with the current microsecond). Optical controller → its `readByte(register)`.
6. ADB: the long read of its register, then the byte lane. TMC. RAMDAC or
   colour video byte (the stored byte; NeXT calls the command register write-only and no
   guest reads any of the three).
7. KMS; SCC; brightness (the stored byte; no guest reads it); memory timing (likewise);
   interrupt status byte; interrupt mask byte; SCR2 byte; SCR1 byte; slot ID byte (3.4.2).
8. BMAP byte; byte $34 reads with bit $20 set while no network is attached and clear while
   one is [measured, 6.6].

#### 3.5.3 Writes
1. Floppy: `Floppy.write` (value, register, the current microsecond); what the controller
   does not model halts with its own error (Floppy specification, 3.5).
2. DSP host port → `writeHostPort`, DSP interrupt update.
3. Printer, ESP, Ethernet.
4. Event counter: ignored. No guest writes it [measured, 6.2]; the earlier code restarted
   the count.
5. Hardclock. Optical controller → its `writeByte(value, register)`.
6. ADB byte write → halt (`ADB.Unsupported.byteWrite`: every guest writes longs). TMC write.
7. RAMDAC write; or colour video byte: store; the command byte written with
   `C16_CMD_CLRINTR` (bit 0) clears $2000 [NeXT, 6.1].
8. KMS; SCC; brightness; memory timing; interrupt status: ignored (3.4.1);
   interrupt mask byte (merged into the long).
9. SCR2 byte 0: "rpi" ($04, the remote interrupt) halts with "Unimplemented SCR2 control:
   remote interrupt" (no guest sets it); "softint1" and "softint2" (bits 0–1) copied to
   status bits 0–1 when they change;
   DSP control write (NeXTDSP specification, 3.2); store; DSP interrupt update. Byte 1 on turbo: store, DSP
   interrupt update. Byte 2: the clock chip's serial lines, driven as NetBSD's next68k
   `rtc.c` drives them: "rtce" (bit 0) clear → RTC interface reset; else start the
   interface on a 0→1 edge of it, and on a falling edge of "rtclk" (bit 1) exchange one
   bit: "rtdata" (bit 2) sent, received bit replaces it in the stored value. Byte 3: DSP memory
   switch, store, DSP interrupt update. Byte 1 on other boards: store.
10. SCR1 and the slot ID: the write is ignored.
11. BMAP: store. Byte $34: twisted pair is selected when the byte written has bits $90 both
    set, and not otherwise [measured, 6.6: the kernels write $90 for it, $00 or $20 for the
    other connector]. Byte $0C → DSP interrupt update.

### 3.6 SCC glue
Decode: $02018000–$02019FFF with (A AND $1FF) < 8. Offsets (A AND $1FF): 0 → channel B
control, 1 → channel A control, 2 → channel B data, 3 → channel A data (reads and
writes; writes to data transmit), 4–7 → the clock-select byte (stored and read back). After
every control/data access the SCC interrupt bit ($00020000) follows the chip's request line.
Reset resets the chip and clock byte. `transmitRequest` and `transmitRequested(byte)` serve
SCC DMA.

### 3.7 DSPBoard

The board's side of the DSP is the module NeXTDSP, specified in
`../MacXTBoard/NeXTDSP/CLEANROOM_SPEC.md` (re-derived in December 2026 from Motorola's
manual, NeXT's kernel and documentation and the logged traffic): the host port's eight
registers at $02008000–$02008007; the DSP's bits of SCR2's top byte (reset, the two mode pins,
"DSPunpk"; "DSPblock" kept); the switch of the DSP's 8192 words of private memory by SCR2 bit
5, in opposite senses on the two kinds of board; DMA between main memory and the host port in
the chip's three modes and NeXT's unpacked one; and the DSP's one interrupt, level 4. What the
machine does with it: 3.4.4 (the interrupt), 3.4.8 and 3.3 (time), 3.5 (the addresses).

### 3.8 NeXTMachine

#### 3.8.1 Construction and reset
`init(rom:, model:, machine = .cube, turbo = false, screen = .standard, scsiTargets = [:],
dimensionROM = nil, dimensionScreen = .standard, floppyDrive = false)
throws`: requires the 68040 (`needs68040`); the CD-ROM drive is the lowest SCSI ID whose
target is removable; build the bus (3.2.1); device time on the ROM's clock (3.1); fresh
processor; CPU reset (reads the vectors through the bus).
`reset()`: fresh processor; instruction count, the three look-ahead points of 3.8.4 step 1
and the ROM sample count, last interrupt level := 0; no wait loop known; device time on the ROM's clock; input
queue and pending motion cleared; a new `DimensionPace`; i860 board reset; bus idle flag
off; device reset (3.2.5); the SSD kernel patch, if set, not installed; shutdown flag and
system-call handler cleared; CPU reset. `idleInstructions` and `restInstructions` are not
cleared. Counters: `instructions`, `idleInstructions`, `restInstructions`.

#### 3.8.2 Input
- `key(keycode, modifiers, down)` and `mouseButton(left:down:)` append to a FIFO (a button
  event records both buttons' current state). `mouseMove(dx, dy)` accumulates. Before a
  button event is appended, any accumulated motion is appended as a motion event and the
  accumulation cleared, so that the click lands where the pointer was moved to.
  `mouseMoveAlone(dx, dy)` does the same with the accumulated motion and then appends
  (dx, dy) as a motion event of its own, delivered in full apart from what follows.
- Delivery (before each batch when anything is pending, only if the guest has read the last
  KMS record): while motion taken from a motion event is owed, nothing else is delivered: when
  instructions ≥ due, one movement record toward the owed motion (as below). Otherwise the
  next queued event (key → bus.key; buttons → bus.mouse(0, 0, buttons) and remember the
  delivered buttons; motion → it becomes the owed motion, delivered at once if due);
  otherwise, if motion is pending and instructions ≥ due: due := now + instructions for
  16,000 µs; send one movement record (below) with the delivered buttons and subtract its
  effect from the accumulated motion.
- Mouse acceleration compensation **[compat]**: NeXTSTEP multiplies a record by a factor
  from size = max(|dx|,|dy|) + min/2: 1 for size ≤ 2, then 2, 4, 6, 8 for sizes 3–6, 10 for
  ≥ 7. Candidate steps: for (limit, factor) in (6,8), (5,6), (4,4), (3,2), (2,1), (1,1), every
  (dx, dy) in 0…limit² with size = limit, in that order. Choose: start with (0,0,1); if
  (min(63, |x|/10), min(63, |y|/10)) has size ≥ 7 use it with factor 10; then any candidate
  with dx·f ≤ |x|, dy·f ≤ |y| and (dx + dy)·f strictly greater than the current best's
  replaces it. Return signed (dx, dy) and the factor.
- That is NeXTSTEP's default mouse speed, "5 2 2 3 4 4 6 5 8 6 10": levels, then threshold and
  factor of each; a record larger than a threshold (dx + dy) gets its factor. Preferences sets
  others ("5 1 1 6 2 7 3 8 5 9 7" is the slowest). The kernel holds the one in use as 20 factors and
  20 thresholds (shorts, unused ones 0) and the number of levels (a long). `mouseScaling()` finds
  the only such place in the first 2 MB and reads it for each record; the default until it is found.

*The Power key* has a line of its own, past this queue: `pressPowerKey()` gives it to the clock chip,
whose interrupt pin is bit 2 of the interrupt status, level 3 (NeXT's `I_POWER`). The bit follows the
pin after every write to SCR2's byte 2, through which the chip is read. `hearsPowerKey`: true if the
mask lets the bit through, false if the mask is 0, else nil. Measured on 23 December 2026: neither ROM
ever lets it through (masks 0 and $08000000); NEXTSTEP 3.3 and OPENSTEP 4.2 do from about 17 s after
the start; while the kernel asks on its console the mask is $A401908B.


#### 3.8.3 Media
`Drive` = cdROM, floppy. `hasMedia(in:)`: CD → the CD target's media flag (nil without a
CD drive); floppy → bus floppy state. `insert(media?, in:)`: CD → insert into or eject a
copy of the target and store it back (no-op without a CD drive); floppy → bus insert.

#### 3.8.4 run(instructions: limit, skippingIdle: false)
Loop while remaining > 0:
1. Looking at the guest:
   - The SSD kernel patch, if set and not installed: `installIfReady` (3.13 item 4).
   - Every 1,000,000 instructions (the first time at once): `reportBoardClock` (3.13 item
     2); then the clock: the processor is *in the ROM* when its PC is below $00020000 or in
     $01000000–$0101FFFF and it is in supervisor state (user programs run at low addresses
     too). Not in the ROM → the full clock, and the count of ROM samples := 0. In the ROM →
     count + 1, and from the second sample in a row the ROM's clock (the guest has
     restarted). **[compat]**
   - With a screen other than the standard one, every 1,000,000 instructions: in the ROM →
     open a window of 500,000,000 instructions; while inside the window, apply
     `extendKernelVideoMemory` (3.9.4).
2. Deliver input if anything is pending (3.8.2). NeXTdimension: catch up if due (3.8.5).
3. Interrupt level from the bus; if non-zero and not (7 while the last level was also 7),
   present it to the CPU. Remember the level. Stop if the CPU is stopped.
4. Batch length: 1 if the last single step made a device access, or a diagnostic hook is set.
   Else min(remaining, quiet instructions + 1), capped by the NeXTdimension's batch limit
   (3.8.5) and by the instructions until the next mouse record when motion is pending (≥ 1).
5. With skipping, no diagnostic hook and the processor known to be in a wait loop: pass over
   the whole length (3.8.7).
6. Else, length 1 — a single step: clear needsAttention; step; instructions += 1; shutdown
   watch (3.8.6); tick; the next is single too if needsAttention is now set.
7. Else, with skipping and a wait loop likely: look for one (3.8.7).
8. Else, with `efficient`: the kernel's delay loop. If it passes over nothing, run a batch
   (below), with skipping no longer than what is missing until a wait loop is likely.
Steps 6 and 8 tell 3.8.7 how many instructions ran, and whether calmly: the whole length, no
device access and no memory write.
After the loop, catch the NeXTdimension up.

Run a batch of n: clear needsAttention; device time not exact (3.2.5); run the core for up
to n instructions, with the host routines if `runsHostRoutines` (3.12) and the compiled
blocks if any — it stops after an instruction that set needsAttention, at a stop, or with
an error; device time exact; instructions += those done; shutdown watch at the PC;
`catchUp(instructions: done)` (3.2.5); then an error the core threw is thrown on. A device
access inside the batch needs no second run: the bus has brought device time to it (3.2.5).

`runStepwise(instructions:)` (the reference the tests compare with): per instruction: step
1, deliver input, catch the NeXTdimension up, interrupt as in step 3 (from the bus's
`interruptLevel`), stop if the CPU is stopped, step, instructions += 1, tick; after the
loop, catch the NeXTdimension up. It has no shutdown watch and no skipping. Both must leave
the machine in the same state, with skipping or without.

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
(3.8.7). Due when `isDue` (32 instructions since the last sync). Batch limit: `batchCap` —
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

#### 3.8.7 Wait loops
**The rule.** With skipping, the machine must be exactly where it would be had every
instruction run: processor, memory, devices. Only what is looked at between batches (step 1 of
3.8.4) and a NeXTdimension's catch-ups may fall on other instructions.

A *wait loop* is a run of at most 64 instructions after which the whole processor state is what
it was before, with no device access and no store in between and the S, M and interrupt-mask
bits of SR the same throughout. While memory stays as it is the processor can only go round it.

*The face* of a loop is the processor state before each instruction of a lap; the *hand* is where
on it the processor is. With the loop goes a stamp of the bus's change counts (`changes`): CPU
writes, reads without side effects, the RAM epoch, DMA's stores and the NeXTdimension's activity.

- **Passing over n instructions**: only if the stamp is still the bus's; otherwise the loop is
  forgotten and the turn goes on as if there were none. `advance(instructions: n)`; instructions
  and idleInstructions += n; restInstructions += n, or with a NeXTdimension its pace is told
  (`passedOver`); hand := (hand + n) mod lap; processor := the face at the hand. A device whose
  turn comes in the last of the n may change memory; the n had not seen that, and the stamp
  sends the next turn to run.
- **Looking**: up to min(length, 64) single-instruction batches, noting the state before each.
  Back in the first state: that is a loop. An access, a store, a changed mode bit or an
  instruction not completed: not one. Changed by a device only: stop, no verdict. 64 without
  coming back: not one. Fewer because the length was short: no verdict.
- **When a loop is likely**: after 256 calm instructions, or when the processor stands on an
  instruction of the loop found last (the guest mostly returns there after an interrupt). After
  "not one": the calm count := 0, and the last loop's place is forgotten, or, if there was none,
  the calm needed is doubled, up to 65,536. Finding one sets it back to 256.
- **Forgotten** when the processor runs, takes an interrupt or is reset. An interrupt that is
  masked does not count.

Tests: `WaitLoopTests.swift` of the application's tests (5.2): seven small loops on both
processors, with timer interrupts, memory changed behind the processor and keys pressed, the
processor compared with the stepwise reference after each of 400 uneven pieces; and, opt-in
(`MACXT_WAIT_HD`), a real boot with and without skipping: processor, memory, picture and disk.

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
  (video size − row bytes × height), 00 54, 4E 71, 4E 71. Plus the pointer
  patterns below.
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
  78) 60 14. Plus the pointer patterns below.
- Pointer patterns, the same on every board (at 0; n = rowLongs as a long, which a MOVEQ
  could not hold at 128, a 2048-pixel row; NOPs, 4E 71, fill the rest of each pattern).
  NeXTSTEP: 7A 46 2D 45 FF F8 BC 79 04 0C 43 58 66 06 7A 48 2D 45 FF F8 → 2A 3C n 2D 45 FF F8
  and five NOPs; 7A 46 2D 45 FF FC 3A 09 BA 79 04 0C 43 58 66 06 7A 48 2D 45 FF FC → 2A 3C n
  2D 45 FF FC and six. OPENSTEP: 7A 46 2D 45 FF F8 0C 46 01 39 66 06 7A 48 2D 45 FF F8 → 2A 3C
  n 2D 45 FF F8 and four; 7E 46 3A 3C 01 39 BA 4A 66 02 7E 48 → 2E 3C n 3A 3C 01 39 and one.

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
3. DMA: after every `tick` and every `advance` (3.2.5), if the DMA controller's count of
   transfers that wrote memory (`memoryStores`, NeXTDMA) is not the one last seen, the
   controller is asked for the span of RAM offsets its stores reached since it was last asked
   (the least offset to the greatest end; it forgets them). Each page of that span has its
   counter advanced by 1 (a span reaching several pages advances each once). A count that
   changed with no span leaves nothing to go by: `ramEpoch` advances instead (rule 5).
4. The PV disk's transfers into memory write through the bytes of main memory directly and
   advance, as a store does, the counter of each page the transfer filled (`address` to
   `address + completed`, once the command completes).
5. Anything else that may change main memory advances `ramEpoch` by 1 and no counter:
   - every mutable use of the bus's `ram` (the guest patches of 3.13 and 3.9.4 that are not
     given to `patchRAM`, tests), once for each use, whatever it changes; reading `ram`
     does not;
   - `patchRAM`, which hands the bytes of main memory to a patch that answers whether it
     changed anything: `ramEpoch` advances once if it did and not at all if it did not (the
     kernel's screen patches and the board-speed patch ask at intervals, and most asks
     change nothing).
6. `codeVersion(at: A)`: A in main memory → `ramEpoch` × 2^32 + the counter of A's page; A in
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
   attached: `StringTableFix.apply` (GuestPatches `CLEANROOM_SPEC.md`, Part 6) to the data read, then, if the machine has a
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
   patch itself is `GuestPatches`' (its `CLEANROOM_SPEC.md`, Part 8).

5. **The MC68060's name** (`ProcessorName.swift`), on that core only: every 100 million
   instructions until a name has been changed, then every 20 million, `reportMC68060Name`
   changes every digit `ProcessorName.digits` finds in the populated part of each bank, and
   across the seams where a bank's memory meets its own mirror or the next bank.

**What is searched again** (`RAMSnapshot.swift`; items 2, 3 and 5). After a search the bus keeps
a snapshot: the RAM epoch and the store counters (3.11) of the pages searched. The next search
is made only if one of them has moved. The board's speed is then looked for in the whole window;
the kernel patches and the name search cover only the pages whose counter has moved, neighbours
as one stretch, widened so that a pattern across the edge is found, or everything if the epoch
has moved.

---

## Part 4 — Not modelled (machine core)
Cycle-accurate CPU/bus timing (fixed 4 clocks per instruction); memory timing registers'
effects; brightness; the fields of SCR1 no guest shows or needs (they read 0, 6.3); writes
to the interrupt status and the event counter; the $02200000 window's real device; SCR2's
remote interrupt (halts); the floppy controller's commands no guest was seen to give
(halt; Floppy specification, 3.5); machines with any processor but the 68040
(refused; nothing of the 68030 boards is modelled); an optical drive (the controller
answers, no disk is behind it); video DMA
beyond retrace interrupts; NextBus boards other than one NeXTdimension in slot 2.

---

## Part 5 — Tests

### 5.1 `Tests/MacXTMachineTests` (this package)

| File | Tests | Behaviour pinned |
|---|---|---|
| `ColorConversionTests.swift` | `colorConversionMatchesEveryWord`; opt-in benchmark (`MACXT_COLOR_BENCHMARK=1`) | 12-bit colour video → RGBA for all 65,536 pixel words, at both row pitches. |
| `DisplayConversionTests.swift` | `monochromeConversionMatchesEveryPackedByte`; opt-in benchmark (`MACXT_DISPLAY_BENCHMARK=1`) | 2-bit monochrome video → RGBA for all 256 byte values, at both row pitches. |
| `CoreHotPathTests.swift` | `blendOracle`, `aliasWideWritesMatchOrderedBytes`, `aliasBoundaryWritesMatchOrderedBytes`, `aliasWritesPreserveCopiedMemory`, `aliasGuestExecutionMatchesStepwise`, `unchangedVideoAliasesKeepSharedStorage`, `mouseRecordsMatchSearch`, `mouseRecordsMatchSearchAtLargeDistances`; four opt-in benchmarks | Memory-write-function aliases (word and long writes equal ordered byte writes, across boundaries, without disturbing copies of memory; batched execution equals stepwise); the mouse record chosen for a movement equals an exhaustive search. |
| `EventCounterTests.swift` | `eventCounterIsTwentyBitsOfMicrosecondsLatchedByItsFirstByte`, `eventCounterPassesTheROMsThreeChecks`, `eventCounterIsNotWrittenAndAnswersAtItsFourBytesOnly` | The event counter of 3.5, with the ROM's three checks of 6.4 replayed. |
| `InputQueueTests.swift` | `queuedInputPreservesOrderAndBackpressure`, `queuedInputResetDiscardsPartiallyConsumedBacklog`; opt-in benchmark | The input queue of 3.8.2. |
| `InterruptPriorityTests.swift` | `interruptPriorityMatchesOrderedRules`; opt-in benchmark | The CPU level for every interrupt status against the rules of 3.4.3. |
| `ROMChecksumTests.swift` | `screenROMChecksumMatchesIndependentCRC`; opt-in benchmark | The ROM checksum after the screen patch (3.9.2) against zlib's CRC-32. |
| `BoardFactsTests.swift` | `machineTypeNamesTheBoardItsModuleDescribes`, `busIsBuiltFromTheBoardsFacts`, `nextBusAnswersOnlyWhereTheBoardHasIt`, `memoryWriteFunctionsOnlyWhereTheBoardBlends`, `colourRegistersAnswerOnlyOnTheStations`, `pictureConversionsAreTheBoards` | For each of the four boards, every fact of its `BoardFacts` (NeXTcube, NeXTstation) as the guest finds it on the bus: memory sizes, the video address and window, SCR1, SCR2 after reset, the interrupt mask reading back, the floppy identity bytes, the interface chip and slot registers, the NeXTdimension's need of a slot, the write-function aliases, the colour registers; and that the machine's picture conversions are the board modules'. |
| `ClockAndBatchTests.swift` | `boardsRunTwiceTheirRealClockAndTheROMOfTheOlderOnesItsOwn`, `deviceTimeFollowsTheClockInUse`, `machineLeavesTheROMsClockOnlyWhenTheProcessorLeavesTheROM`, `deviceAccessInsideABatchSeesTheTimeOfItsInstruction`, `resetInsideABatchIsDoneBeforeItsInstructionsOwnTime`, `onlyThe68040IsAModel` | The clocks of 3.1 on the four boards, a machine's ROM clock at start, after reset and while the processor stays in the ROM; a device access inside a batch reads what it reads one instruction at a time and its time is not passed twice, a memory access moves no device time (3.2.5); a reset inside a batch is done at catch-up; `CPUModel` (2.1). |
| `BusAccessTests.swift` | `aWideReadIsItsBytesAcrossEveryEdgeOfMemory`, `aWideWriteThatFailsHalfwayHasMadeItsUpperHalf`, `registerAccessesAreReportedWholeAndMemoryIsNot` | Words and longs around every edge of ROM, main memory's banks and video memory on the four boards are their bytes, or the error of the first that fails; the order of halves; what the diagnostic observer hears (3.2.3, 3.2.4). |
| `SchedulingTests.swift` | `scheduledSCSIAdvanceMatchesIndividualTicks`, `aRememberedCalmIsWhatTheDevicesWouldAnswer`, `wideReadsOfQuietRegistersAreTheirBytes`; opt-in benchmark | `BusTiming.advance` equals the same number of single ticks, with and without a SCSI transfer, on both kinds of board; 4,000 random device writes, reads, host inputs and changes of clock on each of the four boards, the calm left after each being what the devices answer when asked again (3.3); a word or a long of registers read without side effects is its bytes and leaves the batch running (3.2.5). |

### 5.2 The application's tests
Most of the machine's behaviour is pinned through `NeXTBus` and `NeXTMachine` by the
application's tests in `Tests/MacXTTests`, which import this module with `@testable`. They
are surveyed in Part 9 of the repository's top-level `CLEANROOM_SPEC.md`.

---

## Part 6 — The glue registers: evidence

Measured on MacXT in December 2026 by logging every byte read from or written to SCR1, SCR2,
the slot ID register, the interrupt status and mask, the event counter, brightness, memory
timing, the floppy block's offsets 3 and 6, the colour registers and BMAP, each distinct
access with its count; and by running with one rule or value changed and comparing the
picture after 900 million instructions. ROM Rev 2.5 v66 (NeXTcube, NeXTstation Color) and
Rev 3.3 v74 (NeXTcube Turbo, NeXTstation Turbo Color); NeXTSTEP 3.3 and OPENSTEP 4.2.

### 6.1 NeXT's own descriptions

- **`m68k/intr.h`** (© 1991 NeXT, "Split out from cpu.h"; NeXTSTEP 3.3 Developer disc): the
  status word's fields by level (`I_IPL7_BASE`, `I_IPL7_BITS` …) and every bit's name, level
  and position (`I_TIMER I(6,0,29)`, `I_REMOTE I(5,1,16)`, `I_C16_VIDEO I(3,0,13)` …).
- **The ROM monitor's `s` command** ("Open System Register", described in NeXT's developer
  documentation: "intrstat, intrmask, scr1, scr2 … The values of register bit fields are
  displayed symbolically"). Both ROMs hold a table of the four registers with their addresses
  ($02007000, $02007800, $0200C000, $0200D000) and, for each, the fields with bit position
  and width. Read out of the ROMs:

  | Register | Fields (bits) |
  |---|---|
  | SCR1, Rev 2.5 | sid 31:28 · DMArev 23:16 · CPUrev 15:8 · vmss 7:6 · mmss 5:4 · ccms 1:0 |
  | SCR1, Rev 3.3 on a turbo board | sid 31:28 · machine 15:12 · rev 11:8 · vmss 7:6 · mmss 5:4 · cspd 2:0 |
  | SCR2, Rev 2.5 | DSPreset 31 (shown when 0) · DSPblock 30 · DSPunpk 29 · DSPb 28 · DSPa 27 · rpi 26 · softint2 25 · softint1 24 · mem256K/4M 23:20 · mem1M/4M 19:16 · timeripl7 15 · ROMwait 14:12 · rtdata 10 · rtclk 9 · rtce 8 · ROMovly 7 (shown when 0) · ekgLED 0 |
  | SCR2, Rev 3.3 on a turbo board | DSPreset 31 (shown when 0) · DSPblock 30 · DSPunpk 29 · DSPb 28 · DSPa 27 · rpi 26 · softint2 25 · softint1 24 · DSPtxdint 23 · vmode 12 · rtdata 10 · rtclk 9 · rtce 8 · local 7 · DSPmemen 5 · ekgLED 0 |

  The interrupt table names the 32 status bits as intr.h does.
- **NeXT's `m68k/dev` video header** (© 1989 NeXT, same disc): "Bits for the write-only
  P_C16_CMD_REG register (Warp9C only)": `C16_CMD_CLRINTR 1`, `C16_CMD_INTRENA 2`,
  `C16_CMD_UNBLANK 4`, `C16_CMD_FASTWRITE 8`.
- **The vertical blank rate**: "If the vertical blank rate is 68 hertz, it is useless to pump
  out more than 68 animation frames every second" (README of the BackSpace example, same
  disc).
- NetBSD's next68k `rtc.c`: the three clock lines of SCR2 and how a byte is clocked through
  them; its `cpu.h`: the register addresses.

### 6.2 What the guests access

Both systems from the hard disk on the four boards, with and without a network; with a
floppy disk in the drive and starting from it; the ROM alone at its monitor.

| Register | Seen |
|---|---|
| SCR1 | read on every board, as a long and byte 2 alone |
| slot ID | one long read by the Rev 2.5 ROM; never on a turbo board |
| SCR2 | read and written a byte at a time. Byte 0: bits 7, 4, 1 and 0. Byte 1: $FF, $00, $11, $33, $77 on the NeXTcube (the ROM sizing memory), $00 elsewhere. Byte 2: the clock lines, with $08 beside them on the non-turbo boards and $10 on the turbo boards; bit 7 ("timeripl7") never set. Byte 3: $80, $C0, $A0, $E0, $81, $00, $20 |
| interrupt status | read (tens of thousands of times); never written |
| interrupt mask | written and read back |
| event counter | read only, always the four bytes $0201A000–3 in order (4 to 14 million long reads a run); never written |
| brightness | $50 written to $02010000 by the NeXTcube's guests; never read; the other three bytes never touched |
| memory timing | five bytes written twice by the Rev 2.5 ROM on the NeXTcube ($07 $64 $60 $10 $00, then $1A $78 $60 $10 $00); never read |
| floppy block, offsets 3 and 6 | never read or written, on any board |
| NeXTstation Color | $02018100–3 (RAMDAC) written; $02018180 written $06 and $05 in turn (2800 times each), $04, $00; $02018190 written $0A, $0B; none read; no other address of the block |
| NeXTstation Turbo Color | $0201C000–3 (RAMDAC) written; no other address of the block |
| BMAP (non-turbo) | all 64 bytes written at $020C0000; bytes $20–$2F also at $820C0020; byte $34 read as a long some 900 times a second while no network is attached, 450 times in a whole run with one |
| $02004050 (turbo) | the Ethernet saved limit: 626 long reads with the network on, at that address only |

### 6.3 SCR1, SCR2 and the slot ID: what is needed

| Changed | Result |
|---|---|
| NeXTcube SCR1 with CPUrev $00 instead of $20 | the machine halts in code loaded from the disk, at an instruction ($F039) the 68040 does not have |
| NeXTcube with the Color's $30, the Color with the cube's $20 | the machine halts: the ROM writes to a register of the other board ($02118190), or to its own ROM |
| NeXTcube ccms 0, 1, 2, 3 | the ROM prints "CPU MC68040 16 MHz", "20 MHz", "25 MHz", "33 MHz" |
| NeXTcube mmss 0, 1, 2, 3 | the ROM prints "memory 100 nS", "100 nS", "80 nS", "60 nS" |
| DMArev 0, 1, 2; vmss 0, 2, 3; CPUrev's lower digit 1 | the same banner. With DMArev 0, and with vmss and mmss 0, NeXTSTEP starts to the same picture; OPENSTEP on the Color with DMArev 0 likewise |
| turbo SCR1 with 0 instead of 4 in bits 15:12 | nothing appears on the screen in 900 million instructions |
| turbo SCR1 $00004FFF | same pictures |
| NeXTstation Turbo Color with $00004000 instead of $F0004000 | same pictures, both systems |
| NeXTcube Turbo with $F0004000 | the ROM writes to an address that is no device and the machine halts |
| slot ID register $20000000 on the NeXTcube | the machine halts after 4742 instructions, the ROM writing where nothing is |
| slot ID register 0 on the turbo boards instead of a copy of SCR1 | same pictures; it is not read |
| turbo SCR2 reset $00000000, $00001000, $00000080 instead of $00001080 | NeXTcube Turbo: same pictures with all three. NeXTstation Turbo Color: same with $1000; with "vmode" clear both systems fail to start |

The turbo ROM's monitor shows why 4: its code for `s` takes SCR1 from $02200000, the memory
controller, when bits 15:12 of the long at $0200C000 are 4, and prints that one with the
turbo fields (machine 8 for the NeXTcube Turbo, 5 for the NeXTstation Turbo Color).

So the values: the type digit each board's guests need, the clock select for the board's
25 MHz, and nothing else; the other fields read 0.

### 6.4 The event counter in the ROM's own test

NeXT's system test codes: "d1 Event counter didn't tick after 2 microseconds. d2 Event counter
isn't accurate. d3 Event counter isn't ticking smoothly." The Rev 2.5 ROM's code for them
reads the byte at $0201A000 and drops it, then puts the bytes at $0201A001, 2 and 3 together
as (b1 << 16 | b2 << 8 | b3) AND $FFFFF; after a wait of 1 the count must have changed; after
a wait of 1000 the difference, taken modulo 2^20, must be 900 to 1100; a hundred readings in a
row must go up evenly. Its clock routine extends the 20 bits itself. NeXT's kernel names the
four bytes `eventc_latch`, `eventc_h`, `eventc_m` and `eventc_l`.
With the count not cut to 20 bits the guests start the same: they mask it themselves.

### 6.5 The NeXTstation Color's video command

The kernel writes $06 (unblank, interrupt enabled) and at each interrupt $05 (clear, enable
off) and $06 again. The earlier code took the enable away at each retrace; with the enable
left as written the pictures are the same, both systems.

### 6.6 BMAP byte $34

| | Read | The kernel then writes |
|---|---|---|
| no network, bit $20 reading 1 (as before and now) | $20 | $20; starts without a network |
| no network, the byte read as stored | $00 | $90, twisted pair; NeXTSTEP then stops at "No response from network configuration server. Type Control-C to start up computer without a network connection." |
| network attached, the earlier code ($10 put in) | $10, then $90 | $90 |
| network attached, the byte read as stored (now) | $00, then $90 | $90; the same frames are sent (215 and 214 in two runs) |
| network attached, the selection ignored | | nine frames in the whole run |

The ROM reads the byte once and writes $00 whatever it reads.

### 6.7 The retrace's first time, and the keyboard chip's revision

- The first retrace one period after a reset instead of 1 ms: the same pictures but for one
  spot of 15 pixels in one run.
- `kmsRevision` exchanged between the boards (1 on the NeXTcube, 0 on the turbo boards): the
  same pictures, and a line typed at the single-user shell arrives the same. What the revision
  changes was found later in NeXT's kernel: a turbo board's kernel asks the monitor for it and
  sets the volume by command $C2 if it is not 0, through the output pins if it is; a kernel
  on the other boards does not ask (NeXTKMS specification, 3.2, 3.6 and 4.3).

### 6.8 The earlier code and this one

Both systems from the hard disk on the four boards, 900 million instructions: seven pictures
the same pixel for pixel, one (NeXTSTEP on the NeXTstation Color) different in a spot of 15
pixels. With the network on, pictures differ in a few hundred pixels and the frames sent by
one or two, as two runs of the same code do. Starting from the floppy disk (NeXTstation
Color, NeXTcube Turbo): the same pictures. With a NeXTdimension in the NeXTcube: both screens
the same. The ROMs' system tests pass on the four boards, and their monitors now show
`scr1: 00002002<sid=0,DMArev=0,CPUrev=20,vmss=0,mmss=0,ccms=2>` (NeXTcube), `00003002` with
`CPUrev=30` (NeXTstation Color), and `scr2: 00000000<DSPreset>` (NeXTcube Turbo) and
`00001000<DSPreset,vmode>` (NeXTstation Turbo Color) at the turbo boards' prompt.

### 6.9 The memory-write functions

Added 24 December 2026. Three things of NeXT's describe them; none is a hardware manual.

- **Where each is.** NeXT's names for the addresses, carried by NetBSD's
  `sys/arch/next68k/include/cpu.h` (lines 163–171, BSD licence) with NeXT's notes:
  `P_WF4VIDEO` $0C000000 "w A+B-AB function", `P_WF3VIDEO` $0D000000 "w (1-A)B function",
  `P_WF2VIDEO` $0E000000 "w ceil(A+B) function", `P_WF1VIDEO` $0F000000 "w AB function", and
  `P_WF4MEM` $10000000, `P_WF3MEM` $14000000, `P_WF2MEM` $18000000, `P_WF1MEM` $1C000000 with
  the same four notes; `NMWF` 4, "# of memory write funcs". So the function with the highest
  number has the lowest address.
- **That there are these four, for main and for video memory.** NeXT's *System Test Error
  Codes* (NeXTSTEP 3.3 disk): "Two-Bit Graphics Tests", a1 to a4 "Main memory TBG A*B",
  "ceiling (A+B)", "(1−A)*B", "A+B−A*B function failed", a5 to a8 the same for video memory.
  The three ROMs held (Rev 1.2, 2.5 v66, 3.3 v74) have no test of that group, so no code of a
  ROM shows what a function must answer.
- **What each leaves in a pixel.** NEXTSTEP 3.3's `/usr/lib/NextStep/WindowServer` does the
  four in software, for the boards that lack them, in routines its symbol table names
  `_WF1ConLine` … `_WF4ConLine` (a constant into a line of pixels; `_WF1BmALine` and
  `_WF4BmALine`, which take a bitmap, were read as well and have the same logic). Each works on 32 bits, sixteen pixels,
  at once. Written out and run over every pair of levels (d the pixel in memory, s the
  constant):

  | Routine | Level left | The header's note it is |
  |---|---|---|
  | `_WF1ConLine` | min(3, d + s) | "ceil(A+B)" |
  | `_WF2ConLine` | (d·(3 − s) + 1) / 3 | "(1-A)B", A what is written |
  | `_WF3ConLine` | 3 − ((3 − d)·(3 − s) + 1) / 3 | "A+B-AB" |
  | `_WF4ConLine` | max(0, d + s − 3), which is d·s / 3 cut down | "AB", by being the one left |

  The three that have a note's form exactly have it with 0 for white and 3 for black as the
  levels lie in memory, and with A the level written. The WindowServer's numbers are not the
  header's: its WF1 is the header's WF2, its WF2 the header's WF3, its WF3 the header's WF4.

What stays **[assumed]**: that the board's logic leaves the same levels as this software (a
board's own test, or a system that writes through the functions, would tell); that the
fourth routine is the header's "AB"; what a read gives (3.2.3). MacXT2 was read for these
(`NeXTMotherboard.swift`, 24 December 2026): it has no memory-write functions at all, the
eight ranges being addresses nothing answers, so it settles none of the three.

**Nobody uses them here.** A build that counted every access through the eight ranges
(NeXTcube, Rev 2.5 v66): NeXTSTEP 3.3 to the Workspace and on to 600 million instructions,
and again with a window dragged, Edit started and an icon dragged; OPENSTEP 4.2 to the
Workspace with a window dragged: no write and no read. So the change of 24 December 2026
(the order turned round, and "AB" cut down where it was rounded) changes no picture of
these systems, and the order and levels before it rested on nothing these systems do.
Evidence: `~/Documents/MacXT-provenance/evidence/mwf`.
