# MacXT's packages

## License and attribution

**MacXT is based on Previous NeXT Emulator.** This package is part of the
MacXT project and is distributed under **GPL-2.0-or-later**; see [LICENSE](../LICENSE).
Previous is by Andreas Grabher, Simon Schubiger, Gilles Fétis and its contributors.
See [Previous](https://previous.nextcommunity.net/) and its
[source](https://sourceforge.net/projects/previous/).

The separate M68K package retains its existing MIT license and is not relicensed.
Existing third-party copyright and license notices remain applicable.
No NeXT ROM or operating-system license is granted by this project.

MacXTCore is now a public external repository, `AgentiLoop/MacXTCore`, checked out
locally at `../../MacXTCore`. MacXT consumes a pinned GitHub revision, not an embedded
Core package. No private-repository access is required to resolve dependencies.
Its manifest also pins M68K and i860Xp remotely. See
`../Documentation/PREVIOUS_COMPARISON_CORE.md` for extraction and validation details.

The package inventory below describes the earlier decomposition; other relative
paths and module counts are historical rather than the authoritative build graph.
Use the root `Package.swift`, `Package.resolved`, and each pinned dependency manifest
for the current graph.

The device models and host services are 37 Swift modules in six parent packages. Each
module has its own folder inside its parent, with its sources, tests and documents
(`CLEANROOM_SPEC.md`, `NOTICE.md`, `LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`; the
MacXTPlus modules, `GuestScreen` and the six modules that came out of MacXTCore into
MacXTBoard were never packages of their own and have no `EXTRACTION.json`). Each is its own target and library product.

| Package | What it holds | Modules | Depends on |
| --- | --- | --- | --- |
| [`MacXTHost`](../../MacXTHost/README.md) | Mac-side display, sound and disk images; the guest screen size | EmulatorDisplay, EmulatorAudio, EmulatorMedia, EmulatorMediaHost, GuestScreen | — |
| [`MacXTChips`](../../MacXTChips/README.md) | Standard (non-NeXT) chips and the SCSI target layer | OpticalECC, Z8530, MC68HC68T1Clock, Intel82077, NCR53C90SCSI, SCSITargetKit, MB8795Ethernet, Bt463RAMDAC | MacXTHost |
| [`MacXTBoard`](https://github.com/AgentiLoop/MacXTBoard) | NeXT's own board logic; a public repository of its own since 26 December 2026, checked out beside MacXT (`../../MacXTBoard`) | NeXTOpticalController, NeXTDMA, NeXTKMS, NeXTADB, NeXTHardclock, NeXTPrinterInterface, NeXTTurboMemoryController, NeXTInterfaceChip, NeXTSerial, NeXTDSP, NeXTBoardFacts, NeXTcube, NeXTstation | MacXTChips, MacXTHost, `../DSP` |
| [`MacXTDimension`](https://github.com/AgentiLoop/MacXTDimension) | The NeXTdimension board; public sibling repository at `../../MacXTDimension` | NeXTdimension | MacXTChips, MacXTHost, `../i860Xp` |
| [`MacXTServices`](MacXTServices/README.md) | The guest's private network | UserModeNetwork | MacXTChips |
| [`MacXTPlus`](../../MacXTPlus/README.md) | MacXT's own additions; external sibling package | GuestBrowserHost, PostScriptPrinting, SharedClipboard, SharedFolder, SystemInfoHost, GuestPatches, N11Clock, StartupDisk, NVStore, LANBridge, PVBlock | — |

Two more packages are built from these six:

| Package | What it holds | Depends on |
| --- | --- | --- |
| [`MacXTMachine`](MacXTMachine/README.md) | The emulated machine: the 68040 on its bus, the board, device time, the run loop. One module, `MacXTMachine`, on purpose (its README says why) | MacXTHost, MacXTChips, MacXTBoard, MacXTDimension, MacXTPlus, `../M68K` |
| [`MacXTCore`](MacXTCore/README.md) | The app around the machine: emulation thread, session and setup, window, menus and display, the windowless runner, disk tools. One module, `MacXTCore` | MacXTMachine, MacXTHost, MacXTChips, MacXTDimension, MacXTServices, MacXTPlus, `../M68K`, `../I860` |

The MacXT executable (`../Package.swift`) depends only on `MacXTCore`; its tests also on
`MacXTMachine`. The machine and the modules above that came out of MacXTCore each record the
move in their `NOTICE.md`.

## Module dependencies

Only these modules depend on other modules; the rest depend on none.

| Module | Depends on |
| --- | --- |
| EmulatorMediaHost | EmulatorMedia |
| Intel82077 | EmulatorMedia |
| SCSITargetKit | EmulatorMedia |
| NCR53C90SCSI | SCSITargetKit |
| NeXTOpticalController | OpticalECC |
| NeXTKMS | EmulatorAudio |
| NeXTDMA | Intel82077, MB8795Ethernet, NeXTKMS, NeXTOpticalController |
| NeXTSerial | Z8530 |
| NeXTDSP | DSP (external), EmulatorAudio, NeXTDMA |
| NeXTcube | NeXTBoardFacts |
| NeXTstation | NeXTBoardFacts |
| NeXTdimension | I860 (external), Bt463RAMDAC, GuestScreen |
| UserModeNetwork | MB8795Ethernet |
| GuestBrowserHost | UserModeNetwork |
| PostScriptPrinting | UserModeNetwork |
| SystemInfoHost | UserModeNetwork |
| N11Clock | I860 (external), NeXTdimension |
| LANBridge | MB8795Ethernet |

```
MacXTHost ◀── MacXTChips ◀── MacXTBoard ──▶ ../DSP
    ▲             ▲  ▲
    │             │  └────── MacXTServices ◀──┐
    └─────────────┴───────── MacXTDimension ◀─┴── MacXTPlus ──▶ ../I860
                                  └──▶ ../I860

all but MacXTServices ◀── MacXTMachine ──▶ ../M68K
MacXTMachine and the rest ◀── MacXTCore ◀── the MacXT executable
```

Parent packages depend only on packages to their left in this picture, so there are no
cycles. Keep it that way when moving a module.

## Moving or splitting out a module

1. Move its folder, for example `git mv MacXTChips/Bt463RAMDAC MacXTDimension/Bt463RAMDAC`.
2. Move its `.library`, `.target` and `.testTarget` entries to the other parent's
   `Package.swift`. The `path:` values stay the same, relative to the parent.
3. Where it is used, change `package:` in `.product(name: "Bt463RAMDAC", package: ...)`:
   in the parents' manifests and in `../Package.swift`. Within one parent a dependency
   is the plain module name.
4. Update the module's row and the parents' dependency lines in the READMEs, and the
   `Package.swift` row of its `CLEANROOM_SPEC.md`.

To make a module a package of its own again, give its folder a `Package.swift` with one
library and the same target and test target (the default `Sources/` and `Tests/` layout
already matches). Then add it with `.package(path:)` where it is used.

## Tests

`swift test` in a parent folder runs the tests of all of its modules; in `MacXTMachine` and
`MacXTCore` it runs that package's own. `swift test` at the top of the repository runs only
the app's tests (`Tests/MacXTTests`), which test the machine and the app together.

## Documents

Every module says where its behaviour comes from. A source file's first lines name the
manufacturer's manual it follows (`// Manual: …`), or say that none is held, and the
section of its module's `CLEANROOM_SPEC.md` it was written from. What is in no manual —
NeXT's own board logic, the NeXTdimension, everything in MacXTPlus, the machine's run loop
— is specified in those documents and marked `[compat]` there. `NOTICE.md` and
`PROVENANCE.json` say where each file came from.

The packages as they were before the clean-room rewrite (`<Name>_org`) are no longer in the
repository; the `CLEANROOM_II.md` documents that tell an implementer not to read "any `_org`
copy" mean those.
