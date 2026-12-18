# MacXTDimension

The NeXTdimension NextBus board.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTDimension | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `NeXTdimension` | `NeXTdimension/` | NeXTdimension board: memory map, memory controller, RAMDAC wiring, EEPROM, NBIC; and the board as its host sees it: its host addresses, the pace of its i860 against the host's instructions, the machines it cannot be fitted to (`DimensionSlot.swift`) | — | `I860` (I860 — external, `../I860`), `Bt463RAMDAC` (MacXTChips), `GuestScreen` (MacXTHost) |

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

These readings, and the section below, are of the implementation before the Clean Room II
rewrite (MacXT e60a9d9). The module was written again from `CLEANROOM_II.md` then: today's
`Dimension.swift` keeps the bank sizes, the memory controller's registers and the data-path
registers in plain arrays (`fitted`, `control`, `pathRegisters`) and sets the alpha bytes
one at a time. The tests and the opt-in benchmarks named here still exist and pass; the
timings have not been taken again.

## Inline register banks (cycle 40) — a record of the earlier implementation

`NeXTdimension/Sources/NeXTdimension/Dimension.swift:49,88` (as it was then) stored the data-path
registers in SIMD8 and memory-controller DMA registers in SIMD16, replacing two
heap-backed arrays. Copies carried these registers inline rather than sharing array
storage and detaching it on mutation. Register decoding, initial values, the DMA
11/13 alias, interrupt derivation and public APIs are unchanged. This is a storage
ownership change, not SIMD arithmetic. Dither, flash, RAMDAC and shared RAM/VRAM
storage were not changed. The board's inline footprint increases; process memory
and whole-machine copy costs have not been measured.

`NeXTdimension/Tests/NeXTdimensionTests/RegisterBankTests.swift:13–86` checks all
controller-page offsets, non-dither data-path offsets, register holes, initial
values, access widths, aliases in both directions, copied register independence,
shared RAM, reset boundaries and independent IIC countdowns. Existing package
coverage also exercises CSR interrupts, EEPROM, dither, screen and idle timing.

Run the opt-in benchmark from the repository root:

```
MACXT_ND_REGISTERS_BENCHMARK=1 swift test --package-path Packages/MacXTDimension -c release --filter dimensionRegisterBanksBenchmark
```

`RegisterBankTests.swift:88–127` runs 8192 rounds of 23 register write/read pairs,
with and without retaining a board copy after each round. Each case has one warm-up
and seven measured samples. Setup, output capacity reservation, verification and
destruction are outside timing; public register calls, checksum accumulation and
optional snapshot appends are inside. Every retained register is checked after
timing. The independently calculated checksum is 404706005258240; activity and
VRAM-write counters are checked too. Runs were separate from suites, not isolated
from other host activity.

| Workload | Baseline median ms | Candidate ms | Confirmation ms |
| --- | ---: | ---: | ---: |
| No retained copies | 1.248625 | 0.984667 | 1.029000 |
| Retained copies | 1.756500 | 1.162792 | 1.229917 |

Both storage changes are measured together. These are synthetic register workloads,
not evidence of faster guest boot, rendering, CPU/power use or whole-emulator
execution. Retained copies deliberately stress register copy-on-write. Real-guest
validation and a workload-frequency profile remain outstanding. Do not repeat this
experiment without new evidence.

Dimension Debug/Release suites passed (16 tests reported, three opt-in benchmarks
disabled), the enabled benchmark passed separately, all 397 reported root Release
tests passed, the Release MacXT product built, and both changed Swift analyses were
clean. Logs: `/tmp/macxt-c40-*.log`. Commits: `adafd7c` tests/baseline and `a23f170`
inline banks.

See `../README.md` for how the packages fit together and how to move a module.
