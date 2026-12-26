# MacXTHost

Mac-side services the emulator uses: display, sound, disk images, and the guest screen size
the display and the boards share.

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
| `GuestScreen` | `GuestScreen/` | `ScreenSize`: the guest's screen in pixels (1120 × 832, or MacXT's 1920 × 1080), for the boards and the display alike | — | — |

Package dependencies: none.

Used by other packages: `EmulatorMedia` by `Intel82077` and `SCSITargetKit` (MacXTChips); `EmulatorAudio` by `NeXTKMS` and `NeXTDSP` (MacXTBoard); `GuestScreen` by `NeXTdimension` (MacXTDimension); `EmulatorAudio`, `EmulatorMedia` and `GuestScreen` by the machine (MacXTMachine). The app (MacXTCore) uses every module.

`GuestScreen` came out of `NeXTdimension` when MacXTCore was reorganised; it has no
`EXTRACTION.json` because it was never a package of its own.

## Tests

`swift test` in this folder runs the tests of every module here; `swift test --filter <Module>Tests`
runs one module's.

Historical performance notes

The experiments below describe older revisions, including files and tests that may no
longer exist at these paths. They are retained as history, not as instructions for the
current test suite or evidence that the current implementation has the same timings.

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


### SSD resident-page write-through — cycle 21

Successful writes now patch only resident cache pages after the positioned file
write succeeds, rather than invalidating them and forcing the next read to reload
64 KiB. Missing pages are not admitted by writes, and successful writes preserve
FIFO order. Failed transfers still invalidate every affected page because a prefix
may already have reached the file. The existing lock covers both file and cache
updates (EmulatorMedia/Sources/EmulatorMedia/Media.swift:150–171).

Run `MACXT_SSD_WRITE_CACHE_BENCH=1 swift test -c release --filter ssdWriteCacheBenchmark`
in this package. Each sample performs 2,048 write/read pairs across 64 warmed pages,
with one warm-up and seven measured samples. Each size repeatedly writes the same
pattern; this is a cache-resident synthetic workload, not guest or durable-storage
throughput. Checksums are 526336 for every sample.

| Write/read size | Baseline | Candidate with suite | Isolated confirmation |
| --- | ---: | ---: | ---: |
| 512 bytes | 12.016 ms | 7.317 ms | 7.003 ms |
| 4 KiB | 12.091 ms | 7.519 ms | 7.007 ms |
| 64 KiB | 14.825 ms | 15.426 ms | 11.856 ms |

Small write/read pairs improved in both candidate runs. Full-page timings varied,
including a slower suite run; no stable full-page speedup is claimed. Write-only
workloads now incur resident-page copying and were not benchmarked. No whole-guest
CPU/power saving is established. The prior spanning-read experiments were not repeated.

Regression coverage checks resident and absent pages, boundary-spanning/full-page/
short-final-page writes, retained read snapshots, eviction/revisit, empty and invalid
writes, and complete on-disk contents
(EmulatorMedia/Tests/EmulatorMediaTests/SSDWriteCacheTests.swift:14–42).
Failed partial writes were not fault-injected. Debug/Release Host suites passed
(19 media, 9 display, 18 audio discovered; optional benchmarks skipped except the
write-cache benchmark in the measured Release run). Both changed Swift files passed
source analysis. Full root Release suite built and passed all 396 discovered tests
before and after the cache change. The SSD-selection fixes already present at
`264c345` passed; this cycle did not modify those tests.

Commits: `1eb1501` tests/benchmark, `96d808e` implementation. Local logs:
`/tmp/macxt-c21-{ssd-selection,root-release,root-after,host-debug,write-before,write-after,write-confirm}.log`.




### SSD full-page replacement and write-only costs — cycle 22

A successful write covering an entire resident page now constructs its replacement
from the incoming bytes instead of mutating the old page. This also handles the
short final page. Partial pages still use subrange replacement; write admission,
FIFO order and failure invalidation are unchanged
(EmulatorMedia/Sources/EmulatorMedia/Media.swift:150–175).

The new opt-in `ssdWriteOnlyBenchmark` times only 32 batches of 64 writes per sample.
Each batch changes the pattern. Setup, optional retained page snapshots, reference
updates and byte-for-byte disk/cache/snapshot checks are outside the timed intervals.
It uses one warm-up and seven measured samples. Run
`MACXT_SSD_WRITE_ONLY_BENCH=1 swift test -c release --filter ssdWriteOnlyBenchmark`.
Baseline is cycle 21's resident-update implementation, not the older invalidating
cache. These are synthetic, buffered file writes, not durable-storage or guest timings.

| Cache state | Write size | Baseline | Replacement | Confirmation |
| --- | ---: | ---: | ---: | ---: |
| Absent | 512 B | 2.747 ms | 2.884 ms | 2.878 ms |
| Absent | 4 KiB | 2.876 ms | 2.999 ms | 3.001 ms |
| Absent | 64 KiB | 5.863 ms | 5.939 ms | 6.532 ms |
| Resident | 512 B | 2.994 ms | 3.112 ms | 3.192 ms |
| Resident | 4 KiB | 3.235 ms | 3.402 ms | 3.411 ms |
| Resident | 64 KiB | 7.491 ms | 7.820 ms | 7.839 ms |
| Snapshot held each batch | 512 B | 21.111 ms | 21.486 ms | 21.075 ms |
| Snapshot held each batch | 4 KiB | 21.182 ms | 22.753 ms | 21.625 ms |
| Snapshot held each batch | 64 KiB | 26.133 ms | 8.818 ms | 8.313 ms |

Full-page snapshot-held writes improved substantially in both runs. Other workloads
show no gain; resident full-page writes were approximately 4–5% slower. Absent-page
controls also varied, so these runs do not isolate the cause of the smaller changes.
The targeted snapshot benefit justifies retaining this small change, not claiming a
general write-only speedup. Partial writes with snapshots remain expensive. Comparison
against the pre-cycle-21 invalidating cache, partial-write fault injection and real-guest
CPU/power validation remain outstanding.

The always-enabled regression verifies full-page, multi-page and short-tail overwrites
with retained snapshots and complete file contents
(EmulatorMedia/Tests/EmulatorMediaTests/SSDWriteCacheTests.swift:72–89).
Final Debug/Release Host suites passed (21 media, 9 display, 18 audio discovered,
opt-in benchmarks disabled). Both enabled benchmarks passed separately, including
write/read checksums of 526336. Root Release suite passed all 396 discovered tests.
Both changed Swift files passed source analysis. An intermediate misplaced test
attribute was caught by compilation and corrected before final validation.

Commits: `a993a49` benchmark, `b9e104b` replacement, `f692074` regression.
Logs: `/tmp/macxt-c22-{before,after,confirm,candidate-tests,root,fixed-release,fixed-debug,write-read}.log`.

### SSD partial-write failure recovery — cycle 23

The always-enabled `ssdPartialWriteFailureReloadsChangedPrefix` regression runs its
fault case in a separate process, using the current SwiftPM testing helper and test
bundle. Only that child lowers `RLIMIT_FSIZE` and ignores `SIGXFSZ`; the parent suite
keeps its limits and signal handling. A 60-second watchdog kills a stuck child.
This launcher was verified with this checkout's Swift 6.4.2 SwiftPM helper; it requires
that helper's `--test-bundle-path` argument, not an arbitrary Xcode test runner
(EmulatorMedia/Tests/EmulatorMediaTests/SSDPartialWriteTests.swift:6–26).

A disposable image has five resident pages, including a short final page, and retained
snapshots. A write starts 19 bytes before a page boundary and spans four pages. The
child's file-size limit permits only a prefix ending 23 bytes into the third page;
the transfer then fails with `EFBIG`. The test checks the exact changed prefix and
unchanged suffix on disk, complete cached readback, preserved snapshots, and a
successful full retry after restoring the limit
(EmulatorMedia/Tests/EmulatorMediaTests/SSDPartialWriteTests.swift:28–64).
This exercises actual file I/O and cache recovery without adding a production test
hook. Production code was left unchanged; no performance improvement is claimed.

Run `swift test --filter ssdPartialWriteFailureReloadsChangedPrefix` in this package.
Host Debug/Release suites passed (22 media, 9 display, 18 audio discovered; opt-in
benchmarks disabled), with the isolated child also passing. Root Release suite passed
all 396 discovered tests; Release MacXT built; test source analysis reported no issues.
The initial nested `swift test --skip-build` launcher waited on its parent's SwiftPM
build lock and timed out; invoking the current helper directly resolved that failure.

Commit: `77890c3` regression. Logs: `/tmp/macxt-c23-{partial-debug,child-debug,host-debug,host-release,root,app}.log`.
Remaining: write-only comparison against the older invalidating cache, broader package
redesign, and real-guest CPU/power validation. This covers file-size-limit failure,
not every disk error or a crash-durability guarantee.

### SSD comparison with pre-cycle-21 invalidation — cycle 25

The write-only benchmark now reports snapshot acquisition separately and the sum of
snapshot acquisition plus writes. Without this, invalidation moves reload work outside
the write timer and the comparison hides that cost
(EmulatorMedia/Tests/EmulatorMediaTests/SSDWriteCacheTests.swift:104–133).
The sum is not total elapsed test time: pattern creation, expected-data updates,
byte-for-byte verification and initial warming remain excluded. Snapshot acquisition
includes the existing test assertion and array append overhead.

The old write method from `1eb1501` was temporarily substituted into the current
source, leaving all other code and the enhanced benchmark unchanged. It invalidates
before each write, including failures. The current implementation was then restored
exactly (empty production diff). Each configuration ran separately in Release:
one warm-up plus seven measured samples, 2,048 writes per sample. All disk, cache and
retained-snapshot checks passed. No guest image or running emulator was changed.

Write-only medians, milliseconds:

| Starting state | Size | Current | Old invalidation | Restored current |
| --- | ---: | ---: | ---: | ---: |
| Absent | 512 B | 2.842 | 2.767 | 2.842 |
| Absent | 4 KiB | 3.117 | 2.957 | 2.978 |
| Absent | 64 KiB | 6.123 | 5.940 | 6.011 |
| Warmed once | 512 B | 3.118 | 2.854 | 3.110 |
| Warmed once | 4 KiB | 3.359 | 3.058 | 3.288 |
| Warmed once | 64 KiB | 8.041 | 5.964 | 8.075 |
| Snapshots each batch | 512 B | 21.646 | 3.140 | 21.589 |
| Snapshots each batch | 4 KiB | 21.605 | 3.277 | 22.078 |
| Snapshots each batch | 64 KiB | 8.304 | 6.172 | 8.246 |

With invalidation, the warmed-once case becomes absent after its first batch; it is
not a continuously resident workload. Snapshot mode reacquires all 64 pages each
batch. Medians of each sample's snapshot-plus-write sum (not sums of medians):

| Snapshot/write size | Current | Old invalidation | Restored current |
| --- | ---: | ---: | ---: |
| 512 B | 23.327 ms | 11.008 ms | 23.279 ms |
| 4 KiB | 23.208 ms | 10.990 ms | 23.667 ms |
| 64 KiB | 9.883 ms | 13.534 ms | 9.847 ms |

Separately rerunning the immediate write/read benchmark produced:

| Pair size | Current | Old invalidation | Restored current |
| --- | ---: | ---: | ---: |
| 512 B | 6.980 ms | 13.075 ms | 6.853 ms |
| 4 KiB | 7.136 ms | 12.748 ms | 6.994 ms |
| 64 KiB | 12.237 ms | 15.406 ms | 12.107 ms |

Every pair sample retained checksum 526336. This closes the older-invalidation
comparison: current policy benefits immediate readback and full-page snapshot batches,
but costs more for write-only and partial-page snapshot batches, even including reloads.
Neither policy wins universally. Production remains unchanged; no general cache,
whole-guest, durable-storage throughput or CPU/power improvement is claimed.
A future ownership-aware cache design would need to preserve the immediate-read wins
while addressing partial-page snapshot costs; these measurements alone do not establish
that design or its usefulness in a real guest workload.

Reproduce separately with `MACXT_SSD_WRITE_ONLY_BENCH=1 swift test -c release --filter ssdWriteOnlyBenchmark`
and `MACXT_SSD_WRITE_CACHE_BENCH=1 swift test -c release --filter ssdWriteCacheBenchmark`.
Benchmark instrumentation commit: `ff9e025`. Host Release suites passed for current,
old and restored implementations; final Host Debug passed (22 media, 9 display,
18 audio discovered, opt-ins disabled, plus the isolated partial-write child).
Root Release passed all 396 tests, Release MacXT built, and benchmark source analysis
reported no issues. Logs: `/tmp/macxt-c25-{current,old,restored}-{only,pairs}.log`,
`/tmp/macxt-c25-{host-baseline,old-tests,restored-tests,debug,root,app}.log`.
Broader package redesign and real-guest CPU/power validation remain outstanding.

See `../README.md` for how the packages fit together and how to move a module.
