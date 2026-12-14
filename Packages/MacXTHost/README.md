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

### ATC passive-stream fast path — cycle 7

`ATCFrameCounts.pass` returns immediately once the stream is passive, avoiding
unused position increments and enable/word-width checks. Only `restart()` leaves
that stage, resetting the position as before (EmulatorAudio/Sources/EmulatorAudio/ATCFrameCounts.swift:59–79).
No changes were made to active frame parsing or the audio render callback.

Seven-sample Release medians, five passes over each stream per sample:

| Stream | Before | After | Confirmation |
| --- | ---: | ---: | ---: |
| 20,000 ATC frames | 35.623 ms | 33.721 ms | 32.942 ms |
| Same-length non-ATC stream | 15.202 ms | 12.163 ms | 12.031 ms |

The passive-stream reduction was about 20–21%. Active-stream baseline samples
varied from 33.700 to 36.355 ms; no active-path speedup is claimed. These are
filter microbenchmarks, not measured guest throughput, CPU use or power savings.
Run `MACXT_ATC_BENCHMARK=1 swift test -c release --filter atcFilterBenchmark`.
Checksums are pinned to 1202590410 (ATC) and 1067653800 (passive).

New regression coverage checks disable/word-width transitions during the header,
frames and end of stream, sticky passive behavior, restart, preserved disabled
state, all 257 presence-bit counts, valid explicit counts, and trailing bytes
(EmulatorAudio/Tests/EmulatorAudioTests/ATCFrameCountsTests.swift:82–109).
Debug and Release Host suites passed: 17 media, 9 display and 18 audio tests
discovered, with five opt-in benchmarks skipped. The separately enabled ATC
benchmark passed; source analysis found no issues; root Release MacXT build passed.
Root integration tests and real-guest playback were not rerun. Existing Core edits,
guest disks and the running emulator were left untouched.

Commits: `7fd3924` tests/benchmark, `f7f411c` implementation. Local logs:
`/tmp/macxt-atc-{original,regression,baseline-tests,before,candidate-tests,after,debug,confirm,app}.log`.




See `../README.md` for how the packages fit together and how to move a module.
