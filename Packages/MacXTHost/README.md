# MacXTHost

Mac-side services the emulator uses: display, sound, disk images.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTHost | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `EmulatorDisplay` | `EmulatorDisplay/` | Metal presenter for the guest screen, frame gate, display watchdogs | — | — |
| `EmulatorAudio` | `EmulatorAudio/` | Host sound queue and player; ATC Sound Fix filter | — | — |
| `EmulatorMedia` | `EmulatorMedia/` | `Media` block store for every drive; `DiskImageTools` | — | — |
| `EmulatorMediaHost` | `EmulatorMedia/` | Finding and ejecting discs in the Mac's own optical drives | `EmulatorMedia` | — |

Package dependencies: none.

Used by other packages: `Intel82077` (MacXTChips), `NeXTKMS` (MacXTBoard), `SCSITargetKit` (MacXTChips). The MacXT app uses every module.

## Tests

`swift test` in this folder runs the tests of every module here; `swift test --filter <Module>Tests`
runs one module's.

See `../README.md` for how the packages fit together and how to move a module.
