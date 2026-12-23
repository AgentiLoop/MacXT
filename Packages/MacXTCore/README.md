# MacXTCore

The MacXT app around the machine. The emulated NeXT machine itself is
[`../MacXTMachine`](../MacXTMachine/README.md); this package builds one, runs it on a thread
of its own, shows its picture, hands it the Mac's keyboard, mouse, disks, sound and network,
and keeps the user's setups. One module, `MacXTCore`; the MacXT executable
(`../../Package.swift`) is a `main` that calls into it.

Before the reorganisation this module held the machine too. What left it, and where each
piece is now, is in [`../README.md`](../README.md) and in the `NOTICE.md` of each module
that came out of it (`MacXTMachine`; `NeXTInterfaceChip`, `NeXTSerial`, `NeXTDSP`,
`NeXTBoardFacts`, `NeXTcube`, `NeXTstation` in MacXTBoard; `GuestScreen` in MacXTHost;
`GuestPatches`, `PVBlock`, `SystemInfoHost` in MacXTPlus; the drive-less floppy controller
in MacXTChips; the NeXTdimension's slot rules in MacXTDimension).

## What is in it

| File | What it is |
| --- | --- |
| `Emulator.swift` | The emulation thread: runs the machine a guest millisecond at a time, takes input and media changes from other threads, publishes what the app may know |
| `GuestPace.swift` | When that thread runs and when it sleeps: the guest's time kept to the Mac's with few wakeups, and none while paused |
| `PictureWatch.swift` | What of the guest's screen is shown: a picture once it is finished, and only if it is another |
| `EmulatorSession.swift` | The window's model: the setup, command-line options, Start / Pause / Reset, which disks and network a machine gets, what the toolbar and the menus show |
| `SessionDiskActions.swift`, `SessionDisplayWatch.swift` | The session's panels and alerts for disk images; the once-a-second watch that logs a picture that stands still |
| `MachineSetup.swift` | Saved setups, presets, the ROM files, and their place in the user defaults |
| `MacXTApp.swift` | The entry point (`--windowless`, `--probe-rom`, `--web-host`), the SwiftUI app, its menus and toolbar |
| `MetalDisplay.swift` | The app's use of EmulatorDisplay's renderer, window sizes, and `GuestView` (keyboard map, mouse capture) |
| `DisplayWatchdog.swift` | The diagnostic log and the main-thread watch |
| `Windowless.swift` | `--windowless`: a machine run from the command line for a number of instructions or a script of input, writing its screen to PNG files |
| `SystemInfo.swift` | `SystemInfoReport`: the text about the running machine that MacXTPlus's `SystemInfoHost` services send to the guest |
| `SSDConverter.swift`, `DiskFirstAid.swift` | The disk tools: making an SSD from a hard disk image, and offline repair of a disk image |

## What it may use of the machine

Only `MacXTMachine`'s public interface (`NeXTMachine` and the few types beside it; that
package's `CLEANROOM_SPEC.md` 2.4 lists every member). The app does not reach the bus, the
processor or the board. Something new the app needs from a machine is added there, in
`MachineAccess.swift`, with a row in 2.4.

## Depends on

`MacXTMachine`; `../M68K` (the compiled-code cache it hands the machine) and `../I860` (the
i860 model names); MacXTHost (all five modules); MacXTChips (`Intel82077`,
`MB8795Ethernet`, `MC68HC68T1Clock`, `SCSITargetKit`); MacXTDimension (`NeXTdimension`);
MacXTServices (`UserModeNetwork`); MacXTPlus (all nine modules).

Used by the MacXT executable and its tests.

## Documents

The app is specified in the repository's top-level `CLEANROOM_SPEC.md`: Parts 5–8 (the
emulation thread, the session, setup persistence, the application and its menus), 3.10 (the
System Info report) and Part 9 (the survey of the tests). That document was written before
the machine moved out and says at its head what has changed since. Nothing in this package
models hardware, so no manufacturer's manual applies to it.

## Tests

`swift test` here runs `Tests/MacXTCoreTests` (the SSD pair's selection and persistence, and
the white-frame check).
Nearly all of the app's tests are the repository's own, `Tests/MacXTTests`, run with
`swift test` at the top; they test the machine and the app together.
