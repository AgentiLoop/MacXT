# MacXT application (`Packages/MacXTCore`) — Clean-Room Behavioural Specification

Subject: the executable target `MacXT` of the root `Package.swift`: the emulated NeXT
68040 machine that ties the device packages together (bus, board registers, device time,
run loop, screen-size patches, DSP board glue, guest information services), and the macOS
application around it (session, setup, display, menus).
Audience: an implementation team that must NOT read the existing source. This document
describes observable behaviour, state and interfaces only. It contains no source code.

Status: complete as of its baseline. Part A = machine core (Parts 2–4), which has moved to
`Packages/MacXTMachine/CLEANROOM_SPEC.md` with the machine itself; Part B = application
layer (Parts 5–8), Part 9 = test-suite survey. The sources were in `Sources/MacXT` at the
baseline; the app is now the package `Packages/MacXTCore`.

Scope of evidence: derived by reading all 20 source files listed below and the 57 tracked test files
(MacXT HEAD 4bc92e2). Re-verified 2026-12-11 against HEAD 1f53b49: `Sources/MacXT` and
`Package.swift` are unchanged since 4bc92e2 and every line count in Part 1 still matches; the
22 device packages have since been rewritten from their own clean-room specs with the
interfaces this document relies on unchanged (the originals were kept beside them for a
time as `Packages/<Name>_org`; they are no longer in the repository). Since then MacXTCore
has been reorganised: the machine is `Packages/MacXTMachine`, and what else left the app is
named in Part 1. Every device module used has its own
`Packages/<Parent>/<Name>/CLEANROOM_SPEC.md` (the six parent packages, the 37 modules and
what each depends on are in `Packages/README.md`); the
68040 core is `../M68K`, the i860 `../I860`, the DSP56001 `../DSP56003`, each with its own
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
sets `machine.verboseBoot` (which stores through to the bus) before the emulator starts; session Reset only forwards a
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
Evidence: `NeXTBus.swift:221–224` at the time (the file is now
`Packages/MacXTMachine/Sources/MacXTMachine/NeXTBus.swift`);
`Packages/MacXTChips/Clock/Sources/MC68HC68T1Clock/RTCSerial.swift:42–56` (now `NVRAM.swift`
of that module, specified in its `CLEANROOM_SPEC.md` 3.2).

A machine's chip starts with byte 14 at $09 (verbose); graphical changes it to $01 if
other bits are unchanged. A chip made blank retains zero RAM (getter false). RTC reset
and interface reset preserve RAM; guest serial RAM writes remain raw stores without host
checksum repair. Never implement the setting by recreating all NVRAM or by changing
unrelated clock/timing behavior.
Evidence: `Packages/MacXTChips/Clock/Sources/MC68HC68T1Clock/RTCSerial.swift:15,29–56,125–135,150–163`
(the byte's value before December 2026 was $0B/$03: the "SCSI tests" bit is no longer set).

### Regression acceptance

`Tests/MacXTTests/BootModeTests.swift`. Run the root test
target filtered to `bootMode`; Clock package-only tests do not cover application integration.

1. Lines 8–34: all machine types, initial verbose, false/true/false transitions
   with reset, serially observed byte 14 = $01/$09/$01, other payload bytes unchanged,
   and folded checksum $FFFF.
2. Lines 36–55: fresh-session verbose default, graphical last-session and named-machine
   restoration, and legacy nil setup restoring verbose.
3. Lines 57–67: both selections survive `NeXTMachine.reset()` on every machine type.
4. Lines 69–109: opt-in real boots for both selections. Enable with `MACXT_BOOT_MODE_HD`
   and also supply `MACXT_BOOT_MODE_ROM`. The test copies the disk to temporary storage,
   uses a 68040 with writable SCSI target 0 and floppy enabled,
   and runs ten-million-instruction slices with idle skipping. OCR must find `File Viewer`
   within 240 seconds and two billion instructions. Presence of `MACXT_BOOT_MODE_TURBO`
   selects monochrome Turbo; `MACXT_BOOT_MODE_WIDE` selects 1920×1080.
   `MACXT_BOOT_MODE_SSD` supplies an optional PV disk copied to temporary storage. The SCSI
   clock uses host time; a user network is attached at speed 1000 and stopped on exit.
   Skipping this test is not boot evidence.

---

## Part 1 — File inventory

The table is the baseline's (`Sources/MacXT`, line counts of that time). Since then the
rows marked A have left the app: `Processor`, `MachineTypes`, `BusMemory`, `NeXTBus`,
`BusTiming`, `BoardRegisters`, `BoardRegisterIO` and `NeXTMachine` are the package
`Packages/MacXTMachine` (whose own Part 1 is current); `SCC.swift` is MacXTBoard's
`NeXTSerial`, `DSPBoard.swift` its `NeXTDSP`; `ScreenSize.swift` became GuestPatches'
`HDScreen` (MacXTPlus) and MacXTHost's `GuestScreen`; of `SystemInfo.swift` the services
are MacXTPlus's `SystemInfoHost` and the report stays in the app. The rows marked B are
`Packages/MacXTCore/Sources/MacXTCore/`, together with `Windowless.swift`,
`SSDConverter.swift` and `DiskFirstAid.swift`, which are later than the baseline and not in
the table.

| File | Lines | Part | Responsibility |
|---|---|---|---|
| `Package.swift` (root) | — | — | At the baseline: tools 6.0, macOS 14+, executable `MacXT`, test target `MacXTTests`, depending on the five parent packages of that time (`Packages/MacXTHost`, `MacXTChips`, `MacXTBoard`, `MacXTDimension`, `MacXTServices`; 23 library products) plus `../M68K`, `../I860`, `../DSP`, and built with `-enforce-exclusivity=unchecked`. Now: the executable depends on `Packages/MacXTCore` only and the test target on `MacXTCore` and `MacXTMachine`; everything else is reached through those two (`Packages/README.md`), and the exclusivity flag is `MacXTMachine`'s. |
| `Processor.swift` | 42 | A | `CPUModel` (only 68040 selectable) and `Processor`, a thin wrapper over the M68K library's `MC68040`. |
| `MachineTypes.swift` | 58 | A | `MachineType` (four boards), `NeXTBusError`, `MachineError` and its messages. |
| `SCC.swift` | 56 | A | NeXT address decode, clock byte and interrupt routing around the Z8530 package. |
| `BusMemory.swift` | 143 | A | Static helpers: undecoded window, BMAP mirror fold, NextBus slot register decode, memory-write-function aliases and truth tables, absent-space rule, video → RGBA. |
| `NeXTBus.swift` | 512 | A | `NeXTBus` (conforms to `M68KBus`): ROM/RAM/video maps, NBIC, NeXTdimension slot, device dispatch, device-time exactness, timing constants, host-facing accessors. |
| `BusTiming.swift` | 90 | A | Device time per instruction: SCSI bursts, microsecond ticks, Ethernet passes, quiet-time fast-forward. |
| `BoardRegisters.swift` | 491 | A | Board state: every on-board device, interrupt status/mask and level encoder, SCR1/SCR2, BMAP, event counter, retrace, device-time hooks, reset. |
| `BoardRegisterIO.swift` | 297 | A | Byte read/write decode of the board register space. |
| `DSPBoard.swift` | 206 | A | Board side of the DSP56001: host port, SCR2 DSP bits, memory switch, DMA byte movement, CPU interrupt routing. |
| `NeXTMachine.swift` | 449 | A | `NeXTMachine`: CPU + bus, input queueing and mouse acceleration compensation, media changes, batched run loop with idle-loop skipping, NeXTdimension sync, shutdown detection. |
| `ScreenSize.swift` | 314 | A | `NeXTBus` extension: larger-screen video memory size, ROM display-description patch with CRC fix, early-globals move, kernel patches. |
| `SystemInfo.swift` | 187 | A | Guest services on gateway ports 3334/3335: system report, clipboard copy, uptime. |
| `Emulator.swift` | 331 | B | `Emulator`: the emulation thread; input and media queues, what the app may know, guest-ejection counting. |
| `GuestPace.swift` | 88 | B | `GuestPace`: when that thread runs and when it sleeps. |
| `PictureWatch.swift` | 98 | B | `DrawingWatch`, `StartupPicture`, `ShownPicture`: "finished drawing" picture publication. |
| `EmulatorSession.swift` | 512 | B | `EmulatorSession`: the window's observable model: setup, command-line options, start/pause/reset, media insertion rules, network services, refresh (picture, notices, status log). |
| `SessionDiskActions.swift` | 120 | B | Open/save panels and alerts: new blank hard disk, bootable OPENSTEP CD copy, blank floppy, media validation, Tools disk lookup. |
| `SessionDisplayWatch.swift` | 92 | B | `SessionScreen` (Show Display) and the once-a-second display watch that logs lost frames and a frozen picture. |
| `MacXTApp.swift` | 317 | B | `@main` entry (`--cpu`, `--web-host`, `--probe-rom` CLI), SwiftUI app, menus (Machine, Disk, Debug, Window sizes), toolbar. |
| `MachineSetup.swift` | 339 | B | `ROMKind`, `MachineSetup`, `SavedMachine`, `MachinePreset`, `MachineStore` (user defaults), saved-machine operations, machine menu views. |
| `MetalDisplay.swift` | 269 | B | App subclass of the EmulatorDisplay renderer, window scales, `GuestView` (keyboard map, modifiers, mouse capture), `MetalScreen`. |
| `NeXTScroller.swift` | 125 | new | The guest's scrollers as they are in its picture (8.6). |
| `ScrollHand.swift` | 109 | new | What the wheel does with them (8.6). |
| `DisplayWatchdog.swift` | 91 | B | `DiagnosticLog` (per-process log file and `sample` captures) and `MainThreadWatch` (main-thread hang detector). |
| `Tests/MacXTTests/*.swift` | 57 tracked files, 10,147 lines (61 / 11,042 with four untracked local ZZ diagnostics) | — | Surveyed in Part 9. |

---

## Parts 2–4 — the machine core (Part A): moved

The machine is the package `Packages/MacXTMachine` since MacXTCore was split into the
machine and the app. Its specification moved with it, section numbers unchanged:
**Part 2 (types and interfaces), 3.1–3.9 and Part 4 (not modelled) are now in
`Packages/MacXTMachine/CLEANROOM_SPEC.md`**, which also lists what of that text has been
superseded by module specifications and where it is known to differ from the code. A
reference to "3.4" or "3.8.4" in this document means that section there.

What the app may use of the machine is its public interface, 2.4 of that document: the app
no longer reaches the bus (`machine.bus`), the processor (`machine.cpu`), `NeXTBus` or
`BusMemory`. Where Parts 5–8 below still say `machine.bus.x`, read `machine.x`.

One section of Part 3 stays here, because it is about the app and a MacXTPlus module and
not about the machine:


### 3.10 System information services
The two services are the module `SystemInfoHost` of MacXTPlus since the reorganisation, and
`Packages/MacXTPlus/SystemInfoHost/CLEANROOM_SPEC.md` governs them: in particular the
requests of port 3335, which have since gained `COPY <n>` with a report from the guest and
are not as the last item below has them. The report's text (`SystemInfoReport`) is still
specified here.
- Ports: report 3334, clipboard 3335 (gateway TCP, registered by the application).
- `SystemInfoReport(machine:)` text, one line each, ending with LF:
  "MacXT System Info"; "by Todd Bruss"; "CPU: Motorola 68040"; "Board: <machine type name>";
  "CPU timing: M MHz equivalent"; "Timing model: 4
  clocks/instruction; not measured CPU MHz"; "Instruction budget: X million/device second"
  (Swift default Double formatting of instructionsPerSecond / 10^6); "RAM: R MiB installed";
  "FPU: 68040 integrated FPU (emulated)" (the only processor there is);
  "FPU speed: no independent clock model"; "Video RAM (CPU board): K KiB"; "Screen (CPU
  board): W x H"; "Screen colors (CPU board): 4,096 colors (12-bit)" or "4 grayscale shades
  (2-bit)"; "Network speed: S Mb/s (configured link)"; "Device timing: 1 microsecond
  ticks"; with a NeXTdimension: "NeXTdimension: Intel i860", "NeXTdimension clock: N MHz
  equivalent" (N = the board's instructions a microsecond), "NeXTdimension video RAM: K KiB",
  "NeXTdimension screen: W x H", "NeXTdimension colors: 16,777,216 colors (24-bit)"; finally
  "Disk speed: SCSI DMA 16-byte burst every instruction".
- `SystemInfoService`: on open sends the report as UTF-8 and closes; ignores input.
- `SystemInfoClipboardService(report:, copy:)` (default copy = clear the general pasteboard,
  set the string): accumulates input; a chunk that would make the command longer than 6
  bytes, or a command that is not a prefix of "COPY\n" or "TIME\n", closes the
  connection. "TIME\n" → "TIME <host uptime, 9 decimals>\n", close. "COPY\n" → on the main
  actor copy the report; send "OK\n" or "ERROR\n"; close. After finishing, input is ignored;
  closed() drops the callbacks.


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
  `stop()`, `reset()` (request), `isPaused` (get/set).
- Constants: drawing piece 1,000 instructions; settled 10,000 instructions without picture
  writes. Picture writes = bus videoWrites + board vramWrites.

### 5.2 Run loop
Written again in December 2026. Three parts, of which the first two are values without a clock:
`GuestPace` (when the thread runs and when it sleeps), `DrawingWatch` and `ShownPicture` (what is
a new picture), and `Emulator` (the thread, its lock, the machine).

Each turn:
1. Under the lock take what was asked: media, reset, inputs, and whether the thread was *called*.
   Every request calls, and so does a frame from the network that finds its line empty
   (`NetworkAttachment.whenFramesArrive`).
2. Stopped: end. Media changes (errors ignored); reset (failure := nil or its description; the
   drawing state and its long limit start again; the pace starts again).
3. Paused or failed: publish with picture, then sleep until called. A paused machine takes no turns.
   Inputs stay queued until it goes on, movement added up; presses are dropped, but releases are
   kept, or a key let go of meanwhile would stay down in the guest.
4. Deliver inputs. A drawing that is overdue (5.1, `longestDrawing`, then `drawingInterval`) is
   published; else the status, every 1/60 host s.
5. Run a slice of 1,000 us, in pieces of 1,000 instructions while something is drawn; 10,000
   without a picture write end a drawing, which is then published. A run that executes nothing is
   the failure "CPU stopped". A medium that went without the host taking it is an ejection.
6. Tell the pace what passed, and sleep if it says so.

**The pace.** `due` is the host time at which the guest's present is due.
- *Free:* `due` moves by the host time the work took plus the guest's rest. Work is never waited
  for. What it gained on the real machine (at most 1 s) is given back by resting 1/8 longer, what
  it lost (at most 0.1 s) made up by resting 1/8 shorter; so at rest guest time is host time.
- *Exact* (sound played or recorded): `due` moves by guest time. No call wakes the thread.
- *Disk* (a SCSI command was served): `due` is no later than now; the disk is as fast as the host.
- `due` never falls more than 30 ms behind: that much oversleeping costs no guest time.
- The thread sleeps once the guest is ahead by 12 ms; by 4 ms while the picture moves (two
  pictures within 0.1 guest s; for 0.25 s), under one frame of 68 a second; by 4 ms when exact.
  It sleeps until `due`.
- *Called*, it wakes at once and may go on for one frame and 3 ms, the guest's next look at the
  mouse and the drawing after it, as long as it is under 34 ms ahead. So being ahead costs no delay.

- For 50 guest ms after the guest *sent a frame* it may be waiting for the answer: it is let ahead by
  0.3 ms only, in slices of a quarter, or it would rest up to 12 ms in vain at every question. A frame
  that comes is seen to at once. Listing 1,200 files over NFS: 15 s before this, 2 s with it.

Measured, NeXTSTEP 3.3 idle at its desktop (M-series Mac, network on), before and after: 490 and
about 65 wakeups a second; guest time 1.03 and 1.00 of real; a mouse movement to the finished
picture 8-10 ms and 0.3 ms (median), 15-19 ms and 0.8 ms (worst of 60); a TCP echo through a forwarded
port 2 ms and 0.5 ms; paused, 98 % and 0 % of a processor.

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
romURL := roms[kind]), running, screenSizeChoice
(standard), romURL (a hand-chosen URL also becomes roms[kind]), hardDiskURL, cdURL
(private set), cdDrive (true), hasCDDrive, floppyURL / floppyLocked (private set),
networkOn (true), networkSpeed (10), soundOn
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
  no `--no-network`; `--network-speed N` if N ∈ Ethernet.speeds; `--dimension PATH`; `--screen OPT` matched
  against `ScreenSize.all[].option` (else standard). Start if a ROM was given.

### 6.3 Setup mapping
`setup` getter builds `MachineSetup` (paths from URLs; atcSoundFix nil when on, false when
off; networkSpeed nil when 10). Setter (with
`restoring` set, so nothing is remembered midway): copies every field; a screen not in
`ScreenSize.all` → standard; floppyLocked only with a floppy; invalid network speed → 10;
then remember once. `remember()` writes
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
   floppyDrive: true)`; insert the
   floppy (locked as chosen); atcFrameCountsEnabled := atcSoundFix.
6. Network on: `UserNetwork` with services on WebBrowserProtocol.port (WebBrowserService),
   3334 (SystemInfoService), 3335 (SystemInfoClipboardService), PostScriptPrinting (`gateway.attach(GuestPrinter)`,
   ports 515 and 9100); bus.networkSpeed := networkSpeed; attach.
7. Remember colour, turbo, CPU screen, board screen; view.screen; reset shown-frame state.
   Create the Emulator (mute), start it; begin a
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
  dimension, screen standard, hardDisk, cd, floppy, floppyLocked false,
  cdDrive true, network true, sound true, display automatic, atcSoundFix (nil = on),
  networkSpeed (nil = 10).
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

### 7.9 Ending a machine (`SwitchingOff.swift`)

Added 23 December 2026. A guest is *at work* when its machine has not halted and a kernel listens for
the Power key (MacXTMachine `CLEANROOM_SPEC.md`, 3.8.2); the ROM's monitor is not. The Power key is
MacXT2's idea; what follows from it here is new.

- Quitting (`applicationShouldTerminate`, so also when the Mac shuts down), closing the window
  (`CloseGuard`, before SwiftUI's own window delegate), the Start and the Reset button first ask
  `mayEndMachine(for:)`. With a guest at work the user is asked: **Shut Down**, Cancel, or go on anyway.
- Shut Down presses the Power key, resuming a paused machine first, and keeps the errand. The guest asks
  whether it was meant; MacXT leaves the answer to its user. When the machine has switched itself off,
  the errand is done: quit, close, start again, reset. If the guest is shutting down already, the errand
  just waits for it.
- An errand is dropped if the machine halts for another reason, or if nothing happens for 120 s: the
  answer was no. While the guest shuts down it waits as long as that takes.
- Machine > Press Power Key: the key alone; with the machine off it starts it, as on a NeXT.
- When the window closes (`CloseGuard.windowWillClose`) its machine is switched off, and a start whose
  disk is still being checked comes to nothing. This does not wait for the session to be let go of:
  SwiftUI keeps the session of a closed window, whose machine then went on unseen and kept the disks
  locked, so that Start in the next window failed ("in use by another machine").

Measured without and with the window: in the Workspace of NEXTSTEP 3.3 and OPENSTEP 4.2 the key brings
the panel "Do you really want to turn off the computer?", whose default button is "Turn it off". On the
kernel's console (while starting, or single-user) it asks for `y` or `n`. The four boards switch
themselves off some 20 s later and the file system is marked clean.

### 7.10 The display rests

Added 23 December 2026. While the picture stands still the view's display link is stopped (`MetalDisplay.restingView`,
`wake`): 0.05 s after the last change, three of the guest's frames. The emulation thread calls `Emulator.onNews` for a new picture,
the begin or end of sound, an ejection, a halt or a shutdown; if the display rests, the main thread draws at once. A picture given to the
display wakes it, too, so nothing depends on that call. Meanwhile the session looks ten times a second at the drive lights, the
sound player and the status. The idea, drawing only what changed, is MacXT2's (7acbcf9), which has no display link.

Measured with NeXTSTEP 3.3 idle (`ZZIdleDisplayTests`), always drawing and resting: 138 and 85 wakeups a second, 60
and 8 looks at the display; a movement of the pointer to its frame 13 ms and 0.7 ms (median of 30).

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
- **Machine**: MachineItems; "Screen Size"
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
  `NeXTMachine.rowPixels(color:turbo:screen:)` pixels apart; the picture must equal
  the machine's `rgba` conversion (MacXTMachine 3.2.7) of the same bytes. `upload(board:enabled:screen:)` hands over the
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

### 8.6 The wheel

Added 22 December 2026. NeXTSTEP knows no wheel. The Mac's wheel, and two fingers on a trackpad,
work the scroller of what is under the pointer, as its user would by hand. The idea of having the
wheel do something in the guest is MacXT2's, which presses the arrow keys; those go to the window
that has the keyboard, and move the caret in a text and the history in a Terminal.

**The scroller in the picture** (`NeXTScroller`). Read off the screens of NEXTSTEP 3.3 (grey and
colour, and on the NeXTdimension) and OPENSTEP 4.2, which are the same dot for dot. Levels: black 0, dark 1, light 2,
white 3; other colours are none of them. Across, a scroller is 18 inside its frame, the first and
the last of these a light line (level 2) all along. Upright: the trough, then the arrow up and
the arrow down, 17 each, and a light line. Level: the arrow left, the arrow right, a light line,
the trough. An arrow is nine by nine, in the middle of its button, 4 from the button's
beginning: a dot is dark where twice its distance from the middle is less than its distance from
the tip, half dark where equal. The knob has a white edge, the only white in the trough at the
third dot across; it is as long as from the first to the last of these. Without something to
scroll there are neither arrows nor knob, and so no scroller. The guest's pointer may hide one of
the two light lines and one half of an arrow.

An upright scroller may stand at the very edge of a window, without a frame of its own and with more
of the window above and below it; the guest's WebBrowser has its scroller so, between its tool bar and
its status line (added 24 December 2026). The light line beside the window's edge then goes on past
both ends of the scroller. Where the arrows are not at the end of that line they are looked for along
it, from its end up to 34 above the pointer's height; the scroller ends 35 below where they begin, and
begins where, going up from them, the second and third dot across stop being a knob's (the second
white, or both black: its last line) or the trough's (one light and one dark). The pointer has to be
at its height. Measured: before this the wheel did nothing over a page that WebBrowser draws itself.

*Which one*: the nearest to the left of the pointer that reaches to its height, or the nearest
below it that reaches to its place; the pointer may be on it. None if a black line along the
scroller's direction, 40 or longer where the pointer's own line meets it, is in between: another
window's edge.

**The hand** (`ScrollHand`). What is shown is to move by the wheel's distance: points of a trackpad
in dots of the guest, lines of a wheel as 14 dots each. The greater of the two directions at the
beginning counts for the whole time.
- *Reach*: dots of the document for one of the knob = length of the scroller / length of the knob.
- Up to 4, the knob is taken in its middle, button down, and moved; no further than the trough.
- Above, whole lines of 14 are clicks on an arrow, one for each, none at the end of the trough.
  Measured: NEXTSTEP 3.3 scrolls one line for each click, 14 dots in Edit, about nine in a second;
  forgets those not yet answered when the pointer leaves the arrow; and follows a dragged knob
  within 0.2 s however far it goes. So with more than 4 clicks waiting the knob is taken instead,
  and is moved for those too.
- After 0.3 s without the wheel, or 0.25 s after the last click must have been answered, the button
  is let go and the pointer put back. The same at once when the pointer is moved by more than 8
  dots, a button is pressed, the pointer enters the view or the input is released.
- Nothing is done while a button is held, or with the pointer captured (`CaptureGuestPointer`):
  where the guest has it is not known then.

A page of the guest's WebBrowser is the Mac's own, and the wheel over it goes to the page and not to
the hand, wherever the Mac has been told the page is: shown in the glass, or drawn by the guest from
pictures (`GuestBrowserHost`, `PagePane`).

## Part 9 — Test-suite survey (`Tests/MacXTTests`, Swift Testing)
The survey below is the baseline's. The folder now holds 80 files. `Cube030Tests` and
`ZZTmp030` are gone with the 68030 board (only the 68040 boards are built). Files added
since, not surveyed here: BootModeTests (the addendum at the head of this document),
CorePerformanceTests, CubeBoardTests, DiskFirstAidTests, FrameGateTests, GuestPictureTests,
HostRoutineTests, NVRAMFileTests, OpticalWindowTests, PVBlockTests, PVBlockGuestTests,
PVRootBootTests, RAMPagesTests, SSDConverterTests, SSDKernelPatchTests, SolidStateDiskTests,
StartupDiskSessionTests, StartupPictureBootTests, StringTableFixTests, UnsupportedCPUTests,
WindowlessTests, and the environment-gated ZZDimensionSwitchTimingTests, ZZDrawingRuleTests
and ZZFloppyAppBootTests. Every file imports the machine with `@testable import
MacXTMachine` as well as the app; the modules' own tests are in their packages
(`Packages/README.md`, "Tests").

57 tracked files (ZZDiskBoot and ZZTmp030 are the tracked ZZ files; ZZColorExplore,
ZZDarkForest, ZZDimensionBench and ZZIdleSoak exist only as untracked local files). Many tests are parameterised over `CPUModel.allCases` (only 68040 after the
narrowing in 2.1), and `MachineType.allCases`. Tests gated by an
environment variable need private images and are skipped otherwise.

| File | Area pinned |
|---|---|
| MacXTTests | invalid ROM sizes, memory map and big-endian access, pixel order with padded rows, CPU reset/execution, Metal rendering at native and custom sizes |
| BoardRegisterTests | SCR1/slot ID immutability, BMAP lanes and byte $34, bounded mapping, SCR2 software interrupts and lanes, the status word read-only to the guest, interrupt levels by NeXT's fields and the timer at level 7, level-7 edge rule, reset keeps RAM/VRAM, memory timing, hardclock, event counter |
| BrightnessTests, VideoDMATests, DMATests, NBICTests, DeviceMirrorTests, ShortROMTests | the one brightness byte and its reset; video DMA pointers and armed retrace; DMA channel storage, CSR commands, Ethernet saved start; NBIC lanes, reserved bytes, slot space, bus error vectors; the BMAP mirror; zero-filled ROM upper half |
| KMSTests, GuestKeyTests | KMS commands, records, poll mask, magic keys, mouse records, input queueing, mouse steps never overshoot, sound buffer; GuestView releasing keys/modifiers on menu, resign and focus loss |
| SCCTests, PrinterTests, RTCSerialTests, NVRAMTests, NVRAMROMTests | Z8530 glue and resets, the printer interface with no printer, RTC serial protocol and host time, the NVRAM start image and checksum, opt-in the ROMs writing a blank chip (at the baseline also Cube030Tests: 68030-board quirks, since removed) |
| FloppyTests | the floppy controller on the board: its addresses, a board with no drive, the polling interrupt, reads, writes and a format through the DMA channel, a command no guest gives, media changes |
| ESPTests, ESPSelectionTimingTests, ESPTargetTests, SCSIDMATests, SCSITargetTests, SCSIWriteTests, CDROMDriveTests, DiskClockTests | SCSI controller, the SCSI channel's lines and flushes, targets, writable disks, CD drive and host discs, clock-time rewrite of stale file systems |
| EthernetTests, NetworkTests, NetInfoTests | MB8795 registers and loopback, user-mode network (ARP, BOOTP/DHCP, ICMP, DNS, TCP, UDP, gateway services), NetInfo |
| DSPBoardTests, DSPHostPortTests | the DSP's SCR2 bits and memory switch, host port values, its interrupt, DMA layouts |
| ColorStationTests, TurboBoardTests | identity and memory maps, RGBA conversion, retrace interrupt, Bt463, TMC, ADB, turbo Ethernet, KMS revision |
| DimensionTests, DimensionScreenTests, I860BootMatrixTests | the NeXTdimension in a machine: slot access from the host, cube requirement, the i860 beside the host, picture publication, bigger board screens and the refused-kernel halt (the board by itself is tested in its package) |
| ScreenSizeTests, MemoryWriteFunctionTests | ROM description patch, early globals, kernel patches (NeXTSTEP and OPENSTEP), reset re-patching, search window, menu/option names, window scales; write-function truth tables and display |
| EmulatorTests, EfficiencyTests, SoundBufferTests | picture published only on change and only when finished, continuous drawers shown, batched run = stepwise run, idle skipping keeps time, host floppy ejection; mouse search; sound render |
| SystemInfoTests | report text per board/network speed, host timing without copying |
| MachineSetupTests, SessionNoticeTests, CDEjectSessionTests | remembered setup, per-kind ROMs, presets, saved machines, command line not remembered, missing files, undecodable defaults; notices (safe to quit, why start failed, shutdown wait), disc/floppy insert-eject, CD drive left out, network on/off, mouse capture; live CD cannot be replaced by the host |
| WebBrowserTests | guest web frame conversion, run-length coding, change/scroll encoding, message framing, Tools image matches guest source, address entry, text smoothing |
| DiskBootTests, InstallerBootTests, ZZ* (ColorExplore, DarkForest, DimensionBench, IdleSoak, DiskBoot, Tmp030) | environment-gated diagnostics and benchmarks with real disk/ROM images; not part of the normal run |
