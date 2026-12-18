# MacXT's internal packages

The device models and host services are 34 Swift modules in six parent packages. Each
module has its own folder inside its parent, with its sources, tests and documents
(`CLEANROOM_SPEC.md`, `NOTICE.md`, `LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`; the
MacXTPlus modules, `GuestScreen` and the three modules that came out of MacXTCore into
MacXTBoard were never packages of their own and have no `EXTRACTION.json`). Each is its own target and library product.

| Package | What it holds | Modules | Depends on |
| --- | --- | --- | --- |
| [`MacXTHost`](MacXTHost/README.md) | Mac-side display, sound and disk images; the guest screen size | EmulatorDisplay, EmulatorAudio, EmulatorMedia, EmulatorMediaHost, GuestScreen | — |
| [`MacXTChips`](MacXTChips/README.md) | Standard (non-NeXT) chips and the SCSI target layer | OpticalECC, Z8530, MC68HC68T1Clock, Intel82077, NCR53C90SCSI, SCSITargetKit, MB8795Ethernet, Bt463RAMDAC | MacXTHost |
| [`MacXTBoard`](MacXTBoard/README.md) | NeXT's own board logic | NeXTOpticalController, NeXTDMA, NeXTKMS, NeXTADB, NeXTHardclock, NeXTPrinterInterface, NeXTTurboMemoryController, NeXTInterfaceChip, NeXTSerial, NeXTDSP | MacXTChips, MacXTHost, `../DSP` |
| [`MacXTDimension`](MacXTDimension/README.md) | The NeXTdimension board | NeXTdimension | MacXTChips, MacXTHost, `../I860` |
| [`MacXTServices`](MacXTServices/README.md) | The guest's private network | UserModeNetwork | MacXTChips |
| [`MacXTPlus`](MacXTPlus/README.md) | What MacXT has that Previous does not | GuestBrowserHost, PostScriptPrinting, SystemInfoHost, GuestPatches, N10Clock, StartupDisk, NVStore, LANBridge, PVBlock | MacXTServices, MacXTChips, MacXTDimension, `../I860` |

A seventh package, `MacXTCore`, is the machine and the app built from these: it depends on
all six and on `../M68K` and `../I860` (the DSP56001, `../DSP`, reaches it through
MacXTBoard's `NeXTDSP`). The MacXT executable (`../Package.swift`)
depends only on `MacXTCore`. MacXTCore is being taken apart into the packages above and
new machine modules; each move is recorded in the `NOTICE.md` of the module it went to.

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
| NeXTdimension | I860 (external), Bt463RAMDAC, GuestScreen |
| UserModeNetwork | MB8795Ethernet |
| GuestBrowserHost | UserModeNetwork |
| PostScriptPrinting | UserModeNetwork |
| SystemInfoHost | UserModeNetwork |
| N10Clock | I860 (external), NeXTdimension |
| LANBridge | MB8795Ethernet |

```
MacXTHost ◀── MacXTChips ◀── MacXTBoard ──▶ ../DSP
    ▲             ▲  ▲
    │             │  └────── MacXTServices ◀──┐
    └─────────────┴───────── MacXTDimension ◀─┴── MacXTPlus ──▶ ../I860
                                  └──▶ ../I860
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

`swift test` in a parent folder runs the tests of all of its modules. `swift test` at the
top of the repository runs only the app's tests.

## `*_org` folders

The `<Name>_org` folders are the packages as they were before the clean-room rewrite.
They are kept for reference and are not part of the build.
