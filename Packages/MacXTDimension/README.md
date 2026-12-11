# MacXTDimension

The NeXTdimension NextBus board.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTDimension | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `NeXTdimension` | `NeXTdimension/` | NeXTdimension board: memory map, memory controller, RAMDAC wiring, EEPROM, NBIC | — | `I860` (I860 — external, `../I860`), `Bt463RAMDAC` (MacXTChips) |

Package dependencies: `I860`, `MacXTChips`.

Used by other packages: only the MacXT app. The MacXT app uses every module.

## Tests

`swift test` in this folder runs the tests of every module here; `swift test --filter <Module>Tests`
runs one module's.

See `../README.md` for how the packages fit together and how to move a module.
