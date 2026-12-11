# MacXTBoard

NeXT's own board logic: DMA, KMS, ADB, timers, printer, TMC, optical controller.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTBoard | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `NeXTDMA` | `NeXTDMA/` | NeXT integrated DMA controller (MB610313): channel registers and transfers | `NeXTOpticalController`, `NeXTKMS` | `Intel82077` (MacXTChips), `MB8795Ethernet` (MacXTChips) |
| `NeXTKMS` | `NeXTKMS/` | Keyboard/mouse/sound (KMS) interface, sound output timing, volume | — | `EmulatorAudio` (MacXTHost) |
| `NeXTADB` | `NeXTADB/` | ADB controller registers of the turbo boards (no devices) | — | — |
| `NeXTHardclock` | `NeXTHardclock/` | 16-bit microsecond periodic timer (hardclock) | — | — |
| `NeXTPrinterInterface` | `NeXTPrinterInterface/` | NeXT Laser Printer interface registers (no printer) | — | — |
| `NeXTTurboMemoryController` | `NeXTTurboMemoryController/` | Turbo memory controller (TMC) register bank | — | — |
| `NeXTOpticalController` | `NeXTOpticalController/` | Optical storage processor registers and its ECC engine | — | `OpticalECC` (MacXTChips) |

Package dependencies: `MacXTChips`, `MacXTHost`.

Used by other packages: only the MacXT app. The MacXT app uses every module.

## Tests

`swift test` in this folder runs the tests of every module here; `swift test --filter <Module>Tests`
runs one module's.

See `../README.md` for how the packages fit together and how to move a module.
