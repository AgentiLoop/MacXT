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

## Performance

Opt-in benchmarks (release build, checksums must not change):

```
MACXT_SOUND_RENDER_BENCHMARK=1 MACXT_SOUND_BENCHMARK=1 MACXT_ATC_BENCHMARK=1 \
    swift test -c release --filter Benchmark
```

| Benchmark | Before | After | What changed |
| --- | --- | --- | --- |
| Sound render, stereo / mono / muted | 27.4 / 27.1 / 17.2 ms | 2.3 / 2.4 / 1.7 ms | Ring read as two contiguous runs; no per-sample modulo |
| Sound append + take batches | 54.2 ms | 2.4 ms | Block copies in and out of the ring |
| Sound oversized appends | 13.6 ms | 0.39 ms | Same |
| ATC filter, ATC stream / other stream | 52.2 / 15.0 ms | 33.0 / 15.0 ms | Stage state in stored fields, changed in place |
### SSD spanning-read experiment

Run `MACXT_SSD_SPAN_BENCH=1 swift test -c release --filter ssdSpanningReadBenchmark`
for 1,024 reads per sample from a warmed 4 MiB cache. Seven-sample Release medians
on the development Mac (milliseconds; not guest throughput or power measurements):

| Read size | Original | Pre-sized buffer copy | Direct byte append | Original rerun |
| --- | --- | --- | --- | --- |
| 512 bytes | 0.880 | 0.901 | 0.903 | 0.896 |
| 64 KiB | 1.836 | 2.350 | 1.828 | 1.894 |
| 256 KiB | 4.759 | 6.507 | 4.684 | 4.800 |

Neither candidate was retained: pre-sizing regressed, while direct byte append's
small change did not justify replacing the simpler slice append with unsafe pointer
access. Checksums stayed 250756, 252417 and 252033 respectively. The original
implementation remains. `SSDSpanningReadTests.swift` retains full-byte checks across
page/cache boundaries, write invalidation, independent returned data, and a truncated
file's failed read, plus the opt-in benchmark. Debug/Release package suites and the
Release MacXT product build passed after restoring the original implementation.



See `../README.md` for how the packages fit together and how to move a module.
