# MacXTDimension

The NeXTdimension NextBus board.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTDimension | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `NeXTdimension` | `NeXTdimension/` | NeXTdimension board: memory map, control registers, RAMDAC wiring, ROM, the slot's interface chip registers; and the board as its host sees it: its host addresses, the pace of its i860 against the host's instructions, the machines it cannot be fitted to (`DimensionSlot.swift`) | — | `I860` (I860 — external, `../I860`), `Bt463RAMDAC` (MacXTChips), `GuestScreen` (MacXTHost) |

Package dependencies: `I860`, `MacXTChips`, `MacXTHost`.

Used by other packages: `MacXTMachine` (the machine the board is a part of), `MacXTPlus`
(`N10Clock`) and the app (`MacXTCore`).

## Tests

`swift test` in this folder runs the tests of every module here; `swift test --filter <Module>Tests`
runs one module's.

## Performance

Opt-in benchmark (release build, checksums must not change):
`MACXT_ND_BENCHMARK=1 swift test -c release --filter Benchmark`

| Benchmark | Before | After | What changed |
| --- | --- | --- | --- |
| Board memory traffic, 2,000 rounds | 14.96 ms | 14.78 ms | Bank masks inline (`SIMD4`), not an array |
| 1920 × 1080 picture ×50 | 22.4 ms | 13.3 ms | Alpha raised a pixel word at a time (vectorized) |

These readings are of an implementation two rewrites back (MacXT e60a9d9). The board was
written again in December 2026 from NeXT's NextBus Interface Chip Specification, the code of
NeXT's driver and the guests' traffic (`NeXTdimension/CLEANROOM_SPEC.md`, Part 6): the inline
register banks of cycle 40, their test file and their benchmark went with the earlier code,
whose registers they stored. `dimensionMemoryTrafficIsStable` and the opt-in
`dimensionBenchmark` still exist and pass; the timings have not been taken again.
