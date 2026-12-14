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

Each matrix case copies the supplied disk and deletes its disposable copy; it requires File Viewer and checks clock-chip time against device time (`Tests/MacXTTests/ZZSuperChargerBootTests.swift:29–52,137–182`).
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

Commit 168a943 batches alias word/long writes while preserving boundary fallback and byte counters (Packages/MacXTCore/Sources/MacXTCore/NeXTBus.swift:485–517,572–628).

Commit 8ae3390 replaces mouse ladder scans with a 49×49 lookup and coarse-record shortcut, preserving tie order (Packages/MacXTCore/Sources/MacXTCore/NeXTMachine.swift:27–53). The table holds 2,401 three-Int records and initializes lazily once.

Commit 00e4517 adds copy isolation, synthetic 68040 batched-versus-stepwise execution, and large signed mouse-distance tests (Packages/MacXTCore/Tests/MacXTCoreTests/CoreHotPathTests.swift:105–152).

### Release measurements

Seven-sample medians, one million operations per sample:

RAM alias long writes: 0.026856625 seconds before, 0.007856042 seconds final; approximately 3.42× throughput. Checksum unchanged at 55,705,600.

Mouse record selection: 0.052146750 seconds before, 0.002665917 seconds final; approximately 19.56× throughput. Checksum unchanged at 166,236,357.

These are microbenchmarks, not whole-emulator speedups. Mouse timing excludes lazy table initialization because correctness tests run first. Alias timing measures RAM, not video.

Command: `MACXT_CORE_BENCHMARK=1 swift test --package-path Packages/MacXTCore -c release -Xswiftc -enable-testing --no-parallel`.

Logs: /tmp/macxtcore-redesign-focused-before.log; /tmp/macxtcore-redesign-alias-after.log; /tmp/macxtcore-redesign-mouse-after.log; /tmp/macxtcore-redesign-final.log.

### Verification and limits

All 9 standalone package release tests passed in 0.568 seconds, including both benchmarks. The release executable built successfully with `swift build -c release --product MacXT` (log: /tmp/macxtcore-redesign-app-build.log).

Root integration tests did not compile. The compiler reports missing legacy CPU cases at Tests/MacXTTests/ColorStationTests.swift:43, Tests/MacXTTests/UnsupportedCPUTests.swift:5, Tests/MacXTTests/BoardRegisterTests.swift:174, and Tests/MacXTTests/TurboBoardTests.swift:56 (log: /tmp/macxtcore-redesign-integration.log).

Existing Processor.swift and MachineTypes.swift edits were preserved; unsupported CPU cases were not restored. No real-guest boot matrix or deployment ran. Full integration verification and broader profiling remain outstanding; this is not a completed whole-core redesign.
