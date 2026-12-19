# Application-core optimization results

Baseline: `583ea3d05581d3b3cf2dd7dff3c30a21601885e6`.
Branch: `optimize/core-20261213-235324`.

## Retained change and measurement

The paired-pixel lookup combines two monochrome pixels at a time. Its payload grows from 64 to 1,024 bytes; each combined byte needs two lookups instead of four. The formulas remain unchanged (`Sources/MacXT/BusMemory.swift:61–83`, baseline diff). The alias-writing path calls it at `Sources/MacXT/NeXTBus.swift:501–505`.

Seven-sample median times:

| Operation | Before | After | Decision |
| --- | ---: | ---: | --- |
| Memory-write combination | 0.081933667 s | 0.021420375 s | Retained; approximately 3.8× throughput |
| Interrupt polling zero-pending shortcut | 0.469984208 s | 0.467539500 s | Reverted; insufficient measured benefit |

Evidence: `/tmp/macxt-core-memory-before.log`, `/tmp/macxt-core-memory-after.log`, `/tmp/macxt-core-interrupt-baseline.log`, `/tmp/macxt-core-interrupt-after.log`.

**This is not a measured whole-emulator speedup.** The memory benchmark exercises all byte pairs and four functions, repeated 64 times per sample, with checksum 2,183,659,520. Benchmarks are opt-in using `MACXT_CORE_BENCHMARK`; timing is not a correctness assertion (`Tests/MacXTTests/CorePerformanceTests.swift:5–27,53–71`, baseline diff).

## Verification

| Check | Recorded result | Local evidence |
| --- | --- | --- |
| Baseline automated suite | 392 tests passed, 4.187 s | `/tmp/macxt-core-baseline-tests.log` |
| Final automated suite | 395 tests passed, 4.081 s | `/tmp/macxt-core-final-tests.log` |
| Baseline boot matrix | 12 cases passed, 192.917 s | `/tmp/macxt-core-baseline-boots.log` |
| Final boot matrix | 12 cases passed, 199.034 s; exit 0 | `/tmp/macxt-core-final-boots.log`, `.exit` |
| App bundle | Build completed; exit 0 | `/tmp/macxt-core-bundle.log`, `.exit` |

These suite/matrix durations are verification timings, not performance comparisons.
The final matrix covers NeXTcube, NeXTstation Color, NeXTcube Turbo and NeXTstation Turbo Color at 1×, 2× and 4× (final matrix log lines 6,46,86,126,166,206,246,287,328,369,410,451).

Each matrix case copies the supplied disk and deletes its disposable copy; it requires File Viewer and checks clock-chip time against device time (`Tests/MacXTTests/ZZDiskBootTests.swift`, `boardBootMatrix` and `checkDiskBoot`).
The independent memory-write oracle uses normalized intensities and checks all four functions and all 256×256 byte pairs through the bus. Additional tests cover lanes, banks, boundaries, reset, guest execution and rendering (`Tests/MacXTTests/MemoryWriteFunctionTests.swift:19–135`).

## Review coverage

Direct execution-path review in this continuation:

| File under `Sources/MacXT/` | Read coverage | Disposition |
| --- | --- | --- |
| BusMemory.swift | 1–167 | Retained measured lookup change |
| BusTiming.swift | 1–120 | Preserve SCSI service and quiet-time boundaries (41–118) |
| NeXTMachine.swift | 1–445 | Preserve batching, idle comparison and synchronization (284–443) |
| Processor.swift | 1–83 | No change to delegation (56–81) |
| HostRoutines.swift | 1–139 | Preserve recognition, ordered accesses and early exits (42–137) |
| NeXTBus.swift | 1–609 | Preserve device catch-up and routing (256–296,415–607) |
| Emulator.swift | 1–438 | Preserve locked requests, pacing and publication (179–435) |
| MacXTApp.swift | 1–470 | No measured candidate retained |
| BoardRegisters.swift | 200–449 | Earlier portion awaiting consolidated review |

Remaining device/session/display/storage review coverage is not yet certified here. Reading does not establish optimality or absence of defects; no unmeasured production change is retained.

## Commits and scope

- `48aa223`: opt-in core memory-write throughput measurement.
- `d31a9ff`: paired monochrome-pixel lookup table.
- `c46631b`: interrupt-priority correctness coverage and polling benchmark.

Before this report, the baseline diff changed only `Sources/MacXT/BusMemory.swift` and added `Tests/MacXTTests/CorePerformanceTests.swift`; it contained no extracted-package source changes.

## Limits

- No whole-emulator throughput gain is established.
- The 12 cases are standalone CPU-board tests, not a NeXTdimension matrix.
- Passing tests do not prove all guest workloads or disk integrity.
- Verification logs are local `/tmp` artifacts, not committed fixtures.
- This continuation did not publish or notarize a release.

## MacXTCore package continuation — December 14, 2026

This bounded pass does not inherit the earlier boot-matrix verification.

Commit 168a943 batches alias word/long writes while preserving boundary fallback and byte counters (Packages/MacXTMachine/Sources/MacXTMachine/NeXTBus.swift:485–517,572–628).

Commit 8ae3390 replaces mouse ladder scans with a 49×49 lookup and coarse-record shortcut, preserving tie order (Packages/MacXTMachine/Sources/MacXTMachine/NeXTMachine.swift:27–53). The table holds 2,401 three-Int records and initializes lazily once.

Commit 00e4517 adds copy isolation, synthetic 68040 batched-versus-stepwise execution, and large signed mouse-distance tests (Packages/MacXTMachine/Tests/MacXTMachineTests/CoreHotPathTests.swift:105–152).

### Release measurements

Seven-sample medians, one million operations per sample:

RAM alias long writes: 0.026856625 seconds before, 0.007856042 seconds final; approximately 3.42× throughput. Checksum unchanged at 55,705,600.

Mouse record selection: 0.052146750 seconds before, 0.002665917 seconds final; approximately 19.56× throughput. Checksum unchanged at 166,236,357.

These are microbenchmarks, not whole-emulator speedups. Mouse timing excludes lazy table initialization because correctness tests run first. Alias timing measures RAM, not video.

Command: `MACXT_CORE_BENCHMARK=1 swift test --package-path Packages/MacXTMachine -c release -Xswiftc -enable-testing --no-parallel`.

Logs: /tmp/macxtcore-redesign-focused-before.log; /tmp/macxtcore-redesign-alias-after.log; /tmp/macxtcore-redesign-mouse-after.log; /tmp/macxtcore-redesign-final.log.

### Verification and limits

All 9 standalone package release tests passed in 0.568 seconds, including both benchmarks. The release executable built successfully with `swift build -c release --product MacXT` (log: /tmp/macxtcore-redesign-app-build.log).

Root integration tests did not compile. The compiler reports missing legacy CPU cases at Tests/MacXTTests/ColorStationTests.swift:43, Tests/MacXTTests/UnsupportedCPUTests.swift:5, Tests/MacXTTests/BoardRegisterTests.swift:174, and Tests/MacXTTests/TurboBoardTests.swift:56 (log: /tmp/macxtcore-redesign-integration.log).

Existing Processor.swift and MachineTypes.swift edits were preserved; unsupported CPU cases were not restored. No real-guest boot matrix or deployment ran. Full integration verification and broader profiling remain outstanding; this is not a completed whole-core redesign.

## Sequential package pass — December 14, 2026

This is a targeted six-package performance pass, not an exhaustive redesign or a claim that every inefficiency has been found. These are isolated measurements, not whole-emulator speedups.

### Measurements

Board unity-gain KMS sound without deemphasis/repetition: 6.547 → 2.542 ms (2.58× throughput). All six sound configuration checksums matched.

Chips SCC loopback, five-sample median: 6.517 → 3.473 ms (1.88×). Checksum 127,493,856.

Core 100 monochrome conversions, five-sample median: 14.510 → 4.865 ms (2.98×). Checksum 15,045.

Host cache-resident 64 KiB reads: 40,612.2 → 88,481.8 MiB/s (2.18×). The benchmark uses six alternating backend runs and sorted sample index 3. Smaller reads did not improve: 512-byte reads changed from 668.1 to 646.5 MiB/s; 4096-byte reads from 4968.4 to 4876.6 MiB/s. Standard-backend timings also declined in that run.

Services four true-color conversions, including checksum reduction: 2.238 → 1.224 ms (1.83×). Aggregate checksum unchanged at 5,618,405,096. First candidate run: 1.221 ms; final run after removing bypassed loop: 1.224 ms.

Dimension blanked-fill experiment: 7.416 → 23.800 ms, rejected and reverted. Only the stronger pixel-consuming benchmark was retained.

Board and Services measurements are individual runs, not statistical confidence intervals.

### Changes and coverage

1. Board integer decode fast path: `Packages/MacXTBoard/NeXTKMS/Sources/NeXTKMS/KMS.swift:318–324`. Commits `d905564`, `a79308f`.
2. Chips inline SIMD16 register files: `Packages/MacXTChips/Serial/Sources/Z8530/SCC.swift:63–65`. Added copy/reset and loopback coverage. Commits `6429fc8`, `ad503be`.
3. Core four-pixel lookup and tail: `Packages/MacXTMachine/Sources/MacXTMachine/BusMemory.swift:145–159`. Scalar packed-byte oracle for standard turbo/non-turbo scanout: `Packages/MacXTMachine/Tests/MacXTMachineTests/DisplayConversionTests.swift:6–24`. Commits `6774b52`, `adb0e12`.
4. Dimension pixel-consuming enabled/blanked benchmark: `Packages/MacXTDimension/NeXTdimension/Tests/NeXTdimensionTests/DimensionBenchmarkTests.swift:47–58`. No production change retained. Commit `f94e29f`.
5. Host single-page reads bypass assembly buffer: `Packages/MacXTHost/EmulatorMedia/Sources/EmulatorMedia/Media.swift:124–147`. Zero-based indexing and result ownership across writes: `Packages/MacXTHost/EmulatorMedia/Tests/EmulatorMediaTests/SolidStateTests.swift:60–76`. Commits `5087447`, `7e01661`.
6. Services contiguous true-color copy and opaque alpha pass: `Packages/MacXTServices/GuestBrowserHost/Sources/GuestBrowserHost/WebFrameEncoder.swift:54–62`. Existing scalar oracle covers odd widths, depths, scroll offsets and varying alpha: `Packages/MacXTServices/GuestBrowserHost/Tests/GuestBrowserHostTests/WebFrameEncoderReferenceTests.swift:99–113`. Commit `0761035`.

### Verification and limits

All six standalone package release test commands succeeded. Disabled opt-in benchmarks are skipped; reported test totals do not mean every benchmark executed. Core and Dimension were rerun after final changes/revert. The release executable built with `swift build -c release --product MacXT`.

Root integration tests were retried and still do not compile: missing m68000 at `Tests/MacXTTests/ColorStationTests.swift:43`, `UnsupportedCPUTests.swift:5`, `BoardRegisterTests.swift:174`; missing m68020 at `TurboBoardTests.swift:56`. Existing Processor.swift and MachineTypes.swift edits remain untouched. Unsupported CPUs were not restored.

No real-guest boot, end-to-end performance measurement, deployment, publication or notarization ran. Integration verification and broader profiling remain outstanding.



## Color scanout experiments — cycle 6

Added an independent RGBA oracle that checks all 65,536 input words on both standard
row layouts, including ignored low nibbles, opaque alpha, trailing input bytes and
output copy independence (`Packages/MacXTMachine/Tests/MacXTMachineTests/ColorConversionTests.swift:14–41`).
The opt-in benchmark at lines 44–62 performs 100 conversions per sample, seven samples,
and pins sampled-byte checksums to 14,994 (classic) and 15,351 (turbo).
Run `MACXT_COLOR_BENCHMARK=1 swift test --package-path Packages/MacXTMachine -c release -Xswiftc -enable-testing --filter colorConversionBenchmark`.

| Implementation | Classic median | Turbo median | Decision |
| --- | ---: | ---: | --- |
| Original scalar loop | 13.849 ms | 13.846 ms | Baseline |
| Explicit eight-lane SIMD expansion | 16.327 ms | 16.324 ms | Rejected |
| Packed RGB arithmetic, one multiply | 14.516 ms | 14.514 ms | Rejected |
| Restored original, isolated benchmark | 13.866 ms | 13.888 ms | Retained |

Both candidates passed the exhaustive word oracle but were slower. The original
`BusMemory.swift` was restored exactly, confirmed by git diff. No production optimization,
whole-emulator speedup, or CPU/power reduction is claimed. These warm repeated-frame
measurements do not establish behavior for every screen size or guest workload.
A final benchmark concurrent with the full suite measured 16.812/14.173 ms; do not
compare those contended timings with isolated results.

Final Debug and Release Core suites passed (15 discovered tests; four opt-in benchmarks
skipped in Debug, three in Release with the color benchmark enabled). Source analysis
reported no issues in the new test file. The root Release MacXT product built successfully.
Root integration tests and real-guest boots were not rerun; the earlier documented
legacy-CPU compilation blocker remains unresolved. Existing Core edits, disks and the
running emulator were not modified.

Logs: `/tmp/macxt-core-color-{before,candidate,packed,release,restored,final,debug,app}.log`.
The initial explicit SIMD build required the compiler-suggested `truncatingIfNeeded:`
initializer label before its successful correctness/benchmark run; that experiment was
subsequently removed. Tests and benchmark were introduced in commit `3e7e45f`.

Local evidence under `/tmp/`: `macxt-board-{before,after}.log`, `macxt-chips-{before,fixed}.log`, `macxt-display-{baseline,after}.log`, `macxt-dimension-{before,after}.log` (after is the rejected candidate), `macxt-host-{before,after}.log`, `macxt-services-{before,after,final}.log`, `macxt-packages-{core-final,dimension-final,app-build,integration}.log`. Logs are local artifacts, not committed fixtures.

## Packed white-frame scan — cycle 9

MacXTCore's renderer checks four monochrome pixels per complete byte, with a masked
partial-byte tail, rather than extracting each two-bit pixel. Color scans are unchanged.
The pure predicate is used by upload after its existing length guard
(`Packages/MacXTCore/Sources/MacXTCore/MetalDisplay.swift:22–51`).

An independent scalar oracle checks every individual bit flip in small frames across
all four formats, eleven widths (including partial bytes), three padding sizes, and
three rows with no trailing padding required. This covers invisible alpha, RGB444's
unused nibble, gray tail bits and row padding (`Packages/MacXTCore/Tests/MacXTCoreTests/WhiteFrameTests.swift:6–57`).

Run `MACXT_WHITE_BENCHMARK=1 swift test --package-path Packages/MacXTCore -c release -Xswiftc -enable-testing --filter whiteFrameBenchmark`.
Seven samples of 100 checks alternate frames with different padding, after warmup.
Every sample asserts 100 white results or zero for a visible nonwhite pixel.

| Frame / nonwhite location | Original median ms | Byte scan | Confirmation |
| --- | ---: | ---: | ---: |
| 1120×832 / all white | 35.797 | 9.014 | 9.150 |
| 1120×832 / last pixel | 35.761 | 9.020 | 9.150 |
| 1920×1080 / all white | 79.002 | 19.786 | 20.082 |
| 1920×1080 / last pixel | 79.104 | 19.785 | 20.082 |

This is about 3.9–4.0× throughput for full monochrome scans, not whole-emulator speed.
Early-exit totals were below 0.0003 ms for 100 checks and are too short for meaningful
performance comparisons. No color, real-guest, CPU-utilization or power gain is claimed.
Debug and Release Core suites passed (17 discovered tests, five opt-in benchmarks
skipped); the enabled white-frame benchmark and root Release MacXT build passed.
Source analysis reported no issues. Root integration and real-guest tests were not
rerun; the earlier recorded legacy-CPU compilation issue was not addressed.
Existing Processor.swift/MachineTypes.swift edits and the running emulator were untouched.



## PV block writes with shared RAM — cycle 10

Disk writes now borrow immutable RAM bytes; only disk reads request mutable bytes.
This avoids triggering a whole-array copy when another owner retains guest RAM.
The shared completion loop preserves partial-transfer accounting and EINTR retries;
range validation, permissions and flush behavior are unchanged
(then `Packages/MacXTCore/Sources/MacXTCore/PVBlockDevice.swift:97–139`; the file is now
`Packages/MacXTPlus/PVBlock/Sources/PVBlock/PVBlockDevice.swift`).

Regression coverage checks 512/4096/65536-byte transfers, unaligned RAM offsets,
untouched boundary bytes, disk contents, retained snapshots, read-only rejection,
invalid ranges/commands and partial reads after truncating a disposable image
(`Packages/MacXTPlus/PVBlock/Tests/PVBlockTests/PVTransferTests.swift:21–89`).

Run `MACXT_PV_WRITE_BENCHMARK=1 swift test --package-path Packages/MacXTPlus -c release -Xswiftc -enable-testing --filter pvSharedRAMWriteBenchmark`
(the test moved to MacXTPlus with the device; the numbers below were taken in MacXTCore).
Seven samples each perform 100 warmed-cache 64-KiB writes from 8-MiB RAM. The shared
case retains a snapshot across each write; the unique case does not. Each case checks
checksum 63700 and disk contents; the benchmark checks total written bytes.

| RAM ownership | Original median ms | Immutable write | Confirmation |
| --- | ---: | ---: | ---: |
| Unique | 0.271 | 0.229 | 0.236 |
| Shared | 15.826 | 0.234 | 0.236 |

The shared-RAM microbenchmark takes about 98.5% less elapsed time. This deliberately
exercises copy-on-write pressure, not a measured real-guest workload. Unique-buffer
measurements are very short; no general storage-speed gain is claimed. Writes are
page-cache operations without per-write fsync, not durable-storage throughput.
No whole-emulator speed, CPU-utilization or power improvement has been measured.

Debug and Release Core suites passed (21 discovered tests, six opt-in benchmarks
skipped), as did the enabled benchmark, source analysis and root Release MacXT build.
Root integration and real-guest tests were not rerun; the earlier recorded legacy
CPU issue remains outside this change. Existing Processor.swift/MachineTypes.swift
edits, ssd/ and the running emulator were left untouched.
Commits: ccfc5f2 (coverage/baseline), 6826ca0 (immutable write access).
Logs: `/tmp/macxt-pv-{baseline,before,candidate,after,debug,confirm,app}.log`.

Commits: f86ec99 (pure predicate), 9d43783 (oracle/benchmark). Logs:
`/tmp/macxt-white-{extract,baseline-tests,before,candidate-tests,after,debug,confirm,app}.log`.

## Interrupt priority decoding — cycle 11

Added an ordered-rule oracle covering all pairs of interrupt bits, four masks,
four SCR2 values and classic/turbo boards, plus 20,000 deterministic status/mask
samples per board (`Packages/MacXTMachine/Tests/MacXTMachineTests/InterruptPriorityTests.swift:5–43`).
The benchmark at lines 45–81 cycles masked, low-priority and mixed single-bit
statuses for 1,048,576 decodes per sample, seven samples per case, with SCR2 NMI
enable both off and on. Totals are checked against the oracle.

Run `MACXT_INTERRUPT_BENCHMARK=1 swift test --package-path Packages/MacXTMachine -c release -Xswiftc -enable-testing --filter interruptPriorityBenchmark`.

| Workload / SCR2 | Original median ms | Direct checks | Direct + inline hint | Restored original |
| --- | ---: | ---: | ---: | ---: |
| Masked / 0 | 28.022 | 28.186 | 28.196 | 28.256 |
| Masked / 128 | 27.806 | 28.190 | 28.190 | 28.264 |
| Low / 0 | 27.817 | 28.277 | 28.275 | 28.265 |
| Low / 128 | 27.815 | 28.277 | 28.275 | 28.263 |
| Mixed / 0 | 27.856 | 28.579 | 28.245 | 28.640 |
| Mixed / 128 | 27.865 | 28.242 | 28.241 | 28.309 |

Neither direct priority checks nor an explicit inlining hint showed a convincing
benefit. The restored baseline also shifted, so the small differences are not
attributed confidently to either implementation. Both candidates were rejected;
BoardRegisters.swift was restored exactly, confirmed by git diff. No production
speedup, guest CPU reduction or power saving is claimed. The benchmark includes
status mutation and getter invocation, not only the priority arithmetic. The inline
trial ran concurrently with the oracle; other benchmark runs were isolated.

Final Debug and Release Core suites passed (23 discovered tests, seven opt-in
benchmarks skipped); the enabled benchmark and root Release MacXT build passed.
Source analysis found no issues in the added tests or the candidate. Root integration
and real-guest tests were not rerun; existing legacy-CPU edits remain untouched.
Tests/baseline commit: c5fc848. Local logs:
`/tmp/macxt-interrupt-{baseline-tests,before,candidate-tests,after,inline,debug,restored-tests,restored,app}.log`.

## SCSI scheduling fast path — cycle 12

When SCSI needs service every instruction, `BoardRegisters.outlook` now returns
an immediate deadline without inspecting unrelated device deadlines
(`Packages/MacXTMachine/Sources/MacXTMachine/BoardRegisters.swift:373–378`). The normal
quiet-device path is unchanged. `BusTiming` still executes the normal tick and
all due device work; no DMA bursts or guest instructions are skipped.

Regression coverage compares batched advancement with individual ticks, with and
without an 8 KiB SCSI read, on classic/turbo boards. Checks
include RAM, time, interrupts, SCSI service counts, DMA pointers, ESP registers,
floppy polling and the transition back to quiet scheduling
(`Packages/MacXTMachine/Tests/MacXTMachineTests/SchedulingTests.swift`).

Seven-sample Release medians for one million scheduling queries:

| State | Original ms | Optimized ms | Confirmation ms | Checksum |
| --- | ---: | ---: | ---: | ---: |
| Idle SCSI | 6.815 | 6.857 | 6.531 | 5847204 |
| Active SCSI read | 6.161 | 2.137 | 2.141 | 0 |

The active case uses about 65% less elapsed time in this microbenchmark. No idle
improvement is claimed. The benchmark varies board time synthetically and holds
an active transfer pending; it measures query overhead, not disk throughput or
whole-emulator CPU/power. No real-guest speed or power measurement was performed.

Run `MACXT_SCHEDULING_BENCHMARK=1 swift test --package-path Packages/MacXTMachine -c release -Xswiftc -enable-testing --filter scsiSchedulingBenchmark`.

Debug and Release Core suites passed (25 discovered tests, eight opt-in benchmarks
skipped), as did the enabled benchmark, source analysis and Release MacXT build.
Root integration and real-guest tests were not rerun. Existing Processor.swift and
MachineTypes.swift edits were preserved. The initial test fixture incorrectly used
a bus-mirrored ESP address directly on BoardRegisters; corrected to its canonical
address before committing the baseline.

Commits: 628e853 (tests/benchmark), 1d8ef70 (fast path).
Logs: `/tmp/macxt-scheduling-{baseline,baseline-fixed,before,candidate-tests,after,app,debug,confirm}.log`.

## Input backlog drain — cycle 13

`InputDesk` now consumes events through a head index instead of moving every
remaining event on every delivery. Compaction occurs only after at least 1024
consumed events and at least half of the array has been consumed. A full drain
keeps capacity for reuse; reset releases it. Singleton queues use direct last-element
removal (`Packages/MacXTMachine/Sources/MacXTMachine/NeXTMachine.swift:64–96`).
This changes total backlog removal from quadratic to amortized linear work without
changing guest record backpressure or event order. Retained allocation capacity can
remain at the largest prior queue size until reset; this is not a memory-footprint win.

Regression coverage mixes 4096 key/button events, appends while partly drained,
checks unread-record backpressure/no overrun, refills after draining, and resets a
partly consumed backlog with pending motion
(`Packages/MacXTMachine/Tests/MacXTMachineTests/InputQueueTests.swift:20–77`).

Seven-sample Release medians for draining 32768 events, grouped by queue size:

| Queue size | Original ms | Final candidate ms | Isolated confirmation ms |
| --- | ---: | ---: | ---: |
| 1 | 3.467482 | 3.415695 | 3.323288 |
| 64 | 3.514367 | 3.267162 | 3.147291 |
| 4096 | 5.338875 | 3.294459 | 3.171627 |
| 32768 | 17.970042 | 3.362583 | 3.200250 |

The largest backlog took about 81–82% less time. No confident small-queue speedup
is claimed. Checksums stayed 61580184322048 for singleton batches and
61580199002112 for other sizes. The first head-index candidate slowed singletons
(3.691/3.890 ms); a direct singleton path removed that measured regression.
The final-candidate run included concurrent regression tests; confirmation ran the
benchmark alone. Timing includes machine stepping and KMS reads, excludes enqueue
and machine initialization, and includes clock-call overhead per batch. This is a
synthetic backlog, not evidence of normal typing latency or guest CPU/power gains.

Run `MACXT_INPUT_BENCHMARK=1 swift test --package-path Packages/MacXTMachine -c release -Xswiftc -enable-testing --filter inputQueueBenchmark`.

Final Debug/Release Core suites passed (28 discovered tests, nine optional benchmarks
skipped). Root integration was attempted with the existing input/motion test but
failed to compile because removed CPU cases remain in ColorStationTests.swift:43,
UnsupportedCPUTests.swift:5, BoardRegisterTests.swift:174 and TurboBoardTests.swift:56.
Those unrelated files were not changed. No real-guest tests or power measurements
were run. Commits: 3463a7a tests, c52d793 queue, ef9a463 singleton path.
Logs: `/tmp/macxt-input-{baseline-tests,before,candidate-tests,after,confirm,singleton,final-benchmark,final-debug,final-release,integration}.log`.

## Screen ROM checksum — cycle 14

ROM checksum calculation uses a 256-entry UInt32 lookup table instead of eight
bitwise steps per byte (then `ScreenSize.swift:29–40`; the code is now `ROMChecksum` in
`Packages/MacXTPlus/GuestPatches/Sources/GuestPatches/HDScreen.swift`).
The table adds 1024 bytes of element storage, excluding array overhead, initialized
once. The polynomial, initial value, final complement and big-endian stamp remain
unchanged. No new production dependency or unsafe memory access was added.

Regression tests compare the patched stamp with zlib CRC for three deterministic
ROM payloads, both pixel formats and classic/turbo layouts. They also check the
jump hook, unchanged surrounding bytes, original-array preservation and preservation
of invalid input stamps (`Packages/MacXTMachine/Tests/MacXTMachineTests/ROMChecksumTests.swift:30–57`).

Seven-sample Release medians for 50 preparations of a synthetic 128-KiB color ROM:
original 87.599084 ms; lookup table 29.067166 ms; isolated confirmation 29.020917 ms.
This is about 67% less elapsed time, or 3.0x throughput, for this preparation path.
The aggregate stamp checksum stayed 1286256431600 and is asserted by the benchmark.
The baseline ran alongside the new regression; candidate and confirmation benchmarks
ran alone. Preparation includes description scanning, copying, patching and CRC;
fixture generation and initial warm-up are excluded, including first table initialization.
No whole-app startup, guest execution, CPU utilization or power gain is established.

Run `MACXT_ROM_BENCHMARK=1 swift test --package-path Packages/MacXTMachine -c release -Xswiftc -enable-testing --filter screenROMPreparationBenchmark`.
Core Debug/Release suites passed (30 discovered, ten optional benchmarks skipped);
the enabled Release benchmark passed. Source analysis found no issues in both Swift
files before the final checksum assertion was added. Root integration and real-guest
boot were not rerun; the earlier legacy CPU-case compilation limitation is unresolved.
Commits: 266c386 tests/baseline, 62ab6e4 implementation, 26059db pinned checksum.
Logs: `/tmp/macxt-rom-{baseline,release,after,debug,confirm}.log`.

## Core integration validation repair — cycle 15

The root test target failed to compile because four tests still referenced removed
CPUModel cases. This cycle preserves the current 68040-only production model rather
than restoring unsupported CPUs. Identifier rejection is now checked at the raw-value
boundary, including 68000/68020/68030/68060 and an empty string; the available choice
and 68040 round-trip are pinned (`Tests/MacXTTests/UnsupportedCPUTests.swift:5–14`).
Color and turbo construction tests exercise available models
(`Tests/MacXTTests/ColorStationTests.swift:43–45`,
`Tests/MacXTTests/TurboBoardTests.swift:55–57`). The interrupt-return regression uses
the eight-byte frame for the supported model
(`Tests/MacXTTests/BoardRegisterTests.swift:162–183`).

The initial root Debug test build reproduced the missing-case errors. After repair,
the five directly affected test functions passed in Debug; nine integration test
functions passed in Release, including NMI transitions, reset memory preservation,
and color/turbo pixel conversion. Core Debug and Release suites also passed:
30 discovered, 20 active and ten optional benchmarks skipped. Release MacXT built,
and source analysis reported no issues in all four edited test files.

This is a validation-enabling change, not a runtime optimization. No speed, CPU or
power improvement is claimed. The entire root suite and real-guest boot were not run.
The compiler still reports an unrelated unnecessary `try` in DiskFirstAidTests.swift:83.
Processor.swift:6–11 still has a stale legacy-decoding comment and commented-out cases;
production code was deliberately left unchanged.

Commits: e8a4f2b identifier tests, 7156d0d color construction, 8c4296e interrupt frame,
973fd57 turbo construction. Logs: `/tmp/macxt-core-integration-{before,debug,release,package-debug,package-release,app}.log`.

## SCC interrupt routing — cycle 16

Successful control writes earlier mirrored the chip interrupt twice: once in the
control branch's defer and again after the switch. Data writes now mirror within
their own branch; control writes retain the defer, including on errors. Clock-select
accesses remain independent of the interrupt mirror
(then `Packages/MacXTCore/Sources/MacXTCore/SCC.swift:52–64`; the file is now
`Packages/MacXTBoard/NeXTSerial/Sources/NeXTSerial/SerialPorts.swift`).

New regressions cover both channels, master-enable transitions with a pending source,
transmit clearing, register-8 sends, reset, unrelated interrupt bits, failed writes
with deliberately stale board status, and clock-select access
(now `Packages/MacXTBoard/NeXTSerial/Tests/NeXTSerialTests/SerialRoutingTests.swift`).

Seven-sample Release medians for one million pairs of WR9 register writes (four
control-port byte writes per pair), after 10,000 warm-up pairs:

| Pending source | Baseline ms | Candidate ms | Isolated confirmation ms |
| --- | ---: | ---: | ---: |
| No | 9.484750 | 9.521000 | 8.839167 |
| Yes | 16.382125 | 9.399667 | 9.110875 |

The pending-source candidate is about 43% lower elapsed time in this synthetic
workload; the no-pending candidate shows no improvement. Checksums remain
5558154420000000 and 5558285492000000. Baseline/candidate ran alongside the three
small routing tests; confirmation ran only the benchmark. These short measurements
are not whole-emulator throughput, guest CPU utilization or power measurements.
The benchmark implementation is SCCRoutingTests.swift:65–97.

Core Debug and Release suites passed (34 discovered, 23 active, 11 optional benchmarks
skipped); the enabled benchmark also passed. All ten root SCC integration test
functions passed in Debug and Release. Release MacXT built. Source analysis reported
no issues in both Swift files. An initial edit-tool application corrupted two read-path
lines; the build caught it, those lines were restored, and the final production diff
is only the movement of one mirror call. Full root suite and real-guest boot were not
run; the unrelated DiskFirstAidTests.swift:83 warning remains.

Commits: 0e040db coverage/benchmark; 6def7df production change.
Run `MACXT_SCC_ROUTING_BENCHMARK=1 swift test --package-path Packages/MacXTBoard -c release --filter serialControlRoutingBenchmark`
(the test moved to MacXTBoard with the glue; the numbers above were taken in MacXTCore).
Logs: `/tmp/macxt-scc-routing-{debug-baseline,baseline,candidate,fixed,confirm,debug,release,integration-debug,integration-release,app}.log`.
No parity destinations were supplied or matched in the checked .agent JSON; assumed
none configured, so no mirroring was performed. Broader package redesign and end-to-end
performance/power verification remain incomplete.

## Inline event-counter latch — cycle 17

The four-byte event-counter latch now uses inline `SIMD4<UInt8>` rather than a
copy-on-write array (`Packages/MacXTMachine/Sources/MacXTMachine/BoardRegisters.swift:35`).
The indexed read/write logic is unchanged (`BoardRegisterIO.swift:150–155,217–219`).
This removes the latch's separate array storage without changing other board latches.

New coverage checks lane-0 latching, stable subsequent lanes, 20-bit wrapping,
large elapsed values, mirrored addresses, writes/restart, copied-board isolation
and reset preservation (`Packages/MacXTMachine/Tests/MacXTMachineTests/EventCounterTests.swift:11–50`).
The initial candidate test build exposed an array-only assertion; it was changed
to indexed lane extraction before successful validation.

Seven-sample Release medians for 200,000 four-lane reads, following 1,000 warm-ups:

| Workload | Array baseline ms | Inline isolated ms |
| --- | ---: | ---: |
| Unique board | 3.575833 | 3.438250 |
| Board snapshot retained each iteration | 55.120917 | 40.974458 |

Checksums stayed 50788960 and 76282753. The snapshot workload elapsed time fell
about 26%; the unique-board difference is small. The baseline ran with the two
small correctness tests; the isolated candidate ran only the benchmark. An earlier
candidate measurement alongside the full suite was noisy (4.978125 / 46.188625 ms)
and is not used as an isolated comparison. These are synthetic measurements, not
whole-emulator throughput or CPU/power evidence. Benchmark: EventCounterTests.swift:53–97.

Validation: full Core Debug and Release suites passed (37 discovered; Debug skips
12 opt-in benchmarks, Release enables this benchmark and skips the other 11).
All 16 root BoardRegisterTests functions passed in Debug and Release, including
bus-level event-counter timing and mirrors (Tests/MacXTTests/BoardRegisterTests.swift:325–338).
Release MacXT built; source analysis reported no issues in both changed Swift files.
Full root suite, real-guest boot and end-to-end power/performance validation remain undone.

Commits: 502e3ae baseline tests/benchmark; 9507b6c inline storage and assertion fix.
Reproduce: `MACXT_COUNTER_BENCHMARK=1 swift test --package-path Packages/MacXTMachine -c release -Xswiftc -enable-testing --filter eventCounterReadBenchmark`.
Logs: `/tmp/macxt-counter-{baseline-debug,baseline,inline-debug,inline-debug-fixed,inline-release,inline-isolated,integration-debug,integration-release,app}.log`.
No parity folders were supplied or matched in the checked .agent JSON; assumed none
configured, so no mirroring performed. Running emulator, guest disks and untracked
ssd/ were untouched. Broader package redesign remains incomplete.

## Interrupt fast-path experiments — cycle 18

No production change retained. Tested a zero-pending early return in
`Packages/MacXTMachine/Sources/MacXTMachine/BoardRegisters.swift:150–157`, then an explicit
borrowing getter with the original rules. Neither demonstrated a useful gain.
A mutating getter trial did not compile because the nonmutating bus property at
`NeXTBus.swift:300` accesses it; that variant was abandoned without changing callers.
A malformed intermediate borrowing edit was repaired before compilation.

Existing benchmark (`Packages/MacXTMachine/Tests/MacXTMachineTests/InterruptPriorityTests.swift:44–81`):
1,048,576 status-update/decode iterations, 4096 warm-ups and seven samples per case.
All timing runs below were isolated from other tests; medians in milliseconds:

| Workload / SCR2 | Baseline | Zero-pending guard | Borrowing getter | Restored |
| --- | ---: | ---: | ---: | ---: |
| Masked / 0 | 27.843500 | 27.833167 | 27.948292 | 27.826208 |
| Masked / 128 | 27.866500 | 27.784750 | 27.959833 | 27.826250 |
| Low / 0 | 27.809542 | 27.907667 | 27.961542 | 27.899792 |
| Low / 128 | 27.738125 | 27.922333 | 28.026500 | 27.867875 |
| Mixed / 0 | 27.875875 | 27.892000 | 28.027042 | 28.306333 |
| Mixed / 128 | 27.853750 | 27.950667 | 27.988125 | 27.885208 |

Checksums matched throughout: masked 0, low 3014656, mixed 4718592/4751360.
Small differences and restored-baseline variation do not establish a speedup or
meaningful regression. Board-copy overhead remains an unverified hypothesis;
these measurements do not identify the bottleneck. Do not repeat these candidates
without new profiling evidence. No whole-emulator throughput or power claim.

Both compiling candidates passed the ordered-rule oracle in Debug
(`InterruptPriorityTests.swift:15–42`). After restoration, full Core Debug and
Release suites passed (37 discovered tests, with opt-in benchmarks disabled),
the isolated interrupt benchmark passed, and source analysis found no issues.
Git diff confirmed exact restoration before this report was added. No root-suite,
app build or real-guest validation was rerun this cycle: runtime code is unchanged.

Reproduce: `MACXT_INTERRUPT_BENCHMARK=1 swift test --package-path Packages/MacXTMachine -c release -Xswiftc -enable-testing --filter interruptPriorityBenchmark`.
Logs: `/tmp/macxt-zero-irq-{baseline,oracle,candidate}.log`,
`/tmp/macxt-inplace-irq-build.log`, `/tmp/macxt-borrow-irq-{oracle,benchmark}.log`,
`/tmp/macxt-irq-restored-{debug,release,benchmark}.log`.
No parity folders supplied or matched in checked .agent JSON; assumed none configured.
Running emulator, guest disks and untracked ssd/ were untouched. Broader package
redesign, full root-suite execution and end-to-end CPU/power validation remain.

## Video-alias snapshot ownership — cycle 19

Retained a Core-only change at
`Packages/MacXTMachine/Sources/MacXTMachine/NeXTBus.swift:498–513`: combine two/four
video bytes into a scalar before requesting mutable array storage. Write the
packed value only when at least one lane differs, preserving the changed-byte
counter and leaving the existing boundary fallback and RAM path unchanged.
The original mutable-buffer scope detached shared video storage even for no-op
writes. A first trial using conditional array subscripts still detached in the
Release benchmark; it was replaced by the separate scalar computation/store.

The new opt-in benchmark is
`Packages/MacXTMachine/Tests/MacXTMachineTests/CoreHotPathTests.swift:188–215`.
Each of seven samples holds a fresh reference to the video array during each of
1,024 no-op alias writes. It compares storage addresses while both arrays live,
checks write counters and verifies the zero-filled result. Medians in ms:

| Width | Baseline | Final | Storage detachments across seven samples |
| --- | ---: | ---: | ---: |
| Word | 4.474583 | 0.012958 | 7,168 → 0 |
| Long | 4.208792 | 0.014458 | 7,168 → 0 |

This demonstrates removal of copies in the snapshot-held synthetic workload,
not overall emulator throughput or measured CPU/power savings. The unchanged
RAM alias benchmark checksum was 55,705,600 before/after; medians 7.846833 and
8.871458 ms, with final samples spanning 7.832–9.902 ms. No RAM speedup is claimed.
Changed-video throughput was not benchmarked separately.

Regression coverage at `CoreHotPathTests.swift:217–253` checks all four functions,
word/long widths and four alignments: no-op storage identity, counters, then a
changed write that preserves the held snapshot and matches the pixel oracle.
Full Core Debug and Release suites passed (39 discovered tests, opt-in benchmarks
disabled); both benchmarks ran separately. Root Release build and five selected
memory-write-function tests passed, including guest execution and Metal offscreen
pixels (`Tests/MacXTTests/MemoryWriteFunctionTests.swift:38–135`). Source analysis
of NeXTBus found no issues. Full root suite and real-guest validation were not run.

Reproduce: `MACXT_ALIAS_SNAPSHOT_BENCHMARK=1 swift test --package-path Packages/MacXTMachine -c release -Xswiftc -enable-testing --filter aliasSnapshotWriteBenchmark`.
Logs: `/tmp/macxt-c19-snapshot-baseline.log`, `/tmp/macxt-c19-final-{debug,release,benchmark,ram}.log`,
`/tmp/macxt-c19-root-alias.log`. Commits: cc3f003 benchmark, 6bf283f runtime,
bab3407 regression tests. No parity destinations supplied or found in checked
.agent JSON; assumed none configured. Running emulator, guest disks and ssd/
were untouched. Broader profiling, package work and end-to-end validation remain.

## Changed-video alias measurement — cycle 20

Added an opt-in benchmark at
`Packages/MacXTMachine/Tests/MacXTMachineTests/CoreHotPathTests.swift:255–291`
(commit 8bd2365). Each sample performs 262,144 word or long alias writes:
4,096 cells over 64 passes cycling through all four functions. Every byte changes.
One warm-up is excluded, followed by seven measured samples. Counter deltas,
active pixels, untouched trailing bytes and checksums are checked outside timing.
No snapshots are held; cycle 19 covers no-op/shared-storage separately.

Initial word/long medians: 2.534833/2.577500 ms. Restored-production medians:
2.524042/2.687042 ms. Checksums: 2,088,960/4,177,920.

A read-only buffer-scope trial around NeXTBus.swift:501–507 passed correctness
and snapshot checks but produced word/long medians 2.562958/2.657250 ms, offering
no demonstrated benefit. Trial timing ran alongside three tests, unlike the
standalone baseline/restored runs; this is not a controlled speed comparison.
Reverted exactly (git diff empty). No runtime optimization or CPU/power gain is
claimed. This benchmark uses extreme pixel values, not representative guests.

Core Debug/Release suites passed (40 discovered tests, opt-ins disabled); the
changed-video benchmark passed separately. Test-file source analysis was clean.
Root Release built and ran 396 tests, failing with two issues at
`Tests/MacXTTests/SolidStateDiskTests.swift:33,37`. Both reproduced in isolation.
Cause remains undiagnosed; no SSD behavior was changed. Full-root green status
remains blocked. Real-guest and end-to-end CPU/power validation were not run.

Reproduce: `MACXT_ALIAS_CHANGED_BENCHMARK=1 swift test --package-path Packages/MacXTMachine -c release -Xswiftc -enable-testing --filter aliasChangedVideoBenchmark`.
Logs: `/tmp/macxt-c20-{baseline,buffer-trial,restored,debug,release,root-suite,ssd-isolated}.log`.
No parity destinations supplied/found in checked .agent JSON; assumed none
configured. Existing untracked ssd/ was not edited. Broader profiling/package
redesign and SSD-selection integration-failure diagnosis remain.

## Whole-emulator board-clock caching — cycle 21

Baseline `2e55ac4`. `NeXTBus.reportBoardClock` (`Packages/MacXTMachine/Sources/MacXTMachine/BoardClock.swift:9`) scanned the first 32 MB of RAM twice with `memmem` every 1,000,000 instructions (`NeXTMachine.swift:352–356`). A `sample` of the release build showed ~376 of ~9,000 samples (about 4%) in that scan. The bus now remembers the `machine_slot[0]` offset in `boardClock`; while its clock bytes still read 50/66 the function returns early, and only a reboot that rewrites them (or the first lookup) rescans.

Whole-emulator windowless runs (NeXTSTEP 3.3 SSD image copy, `--clock 770000000 --instructions 5000000000`, run to the guest's 705,032,704-instruction idle stop):

| Run | Host seconds | Million instructions a second |
| --- | ---: | ---: |
| Before | 103.1–104.5 | 47.9–48.5 |
| After | 101.56 | 49.2 |

The screenshot at 5e9 instructions was byte-identical before/after, and the SSD image copy was unchanged. This is a measured whole-emulator speedup of roughly 2–3%, measured on one disk image on one host; the idle desktop is the workload.

Core Release suite: 40/40 passed. Root `swift test` at baseline already fails the five timing-sensitive `EmulatorTests` (reproduced with `git stash`), plus two `firstAid`/`DiskFirstAid` tests that fail under parallel load; both sets pass when run alone or in isolation (`--filter EmulatorTests` is 3 issues on both baseline and after). `SolidStateDiskTests` pass (3/3).

Logs: `/tmp/macxt-5b3.log`, `/tmp/macxt-5b-after.log`, `/tmp/macxt-sample3.txt`, `/tmp/macxt-sample4.txt`.
