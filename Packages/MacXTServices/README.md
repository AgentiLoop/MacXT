# MacXTServices

Mac-side network services on the guest's private network.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTServices | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `UserModeNetwork` | `UserModeNetwork/` | Unprivileged user-space NAT network for the emulated Ethernet | — | `MB8795Ethernet` (MacXTChips) |
| `GuestBrowserHost` | `GuestBrowserHost/` | Mac side of the guest's WebBrowser (off-screen WebKit) | `UserModeNetwork` | — |
| `PostScriptPrinting` | `PostScriptPrinting/` | LPD/JetDirect print services that pass PostScript to a Mac queue | `UserModeNetwork` | — |

Package dependencies: `MacXTChips`.

Used by other packages: only the MacXT app. The MacXT app uses every module.

## Tests

`swift test` in this folder runs the tests of every module here; `swift test --filter <Module>Tests`
runs one module's.

## Performance

Opt-in benchmarks (release build, checksums must not change):

```
MACXT_WEB_BENCHMARK=1 MACXT_NET_BENCHMARK=1 swift test -c release -Xswiftc -enable-testing --filter Benchmark
```

| Benchmark | Before | After | What changed |
| --- | --- | --- | --- |
| Internet checksum, 100,000 × 1,500 bytes | 4.68 s | 4.7 ms | 16-bit words from memory into a 64-bit sum, carries folded once |
| Web page conversion, 4 × 1120 × 832, true colour / 256 colours | 8.5 / 9.2 ms | 2.4 / 7.4 ms | One loop per depth over raw pointers |
| Web text sharpening, 4 pages | 114 ms | 39 ms | Separable 3×3 minimum and maximum |
| Run-length coding, 4 pages × 3 units | 126 ms | 52 ms | Units compared in place, one load each |
| Frame updates, 8 pages at 256 colours | 64 ms | 37 ms | Same run-length coder |

### Rolling-row sharpening

The separable sharpening pass retains only three rows of horizontal extrema instead
of two full-frame scratch arrays. Scratch payload is `8 * width * min(height, 3)`
bytes, excluding input/output arrays and allocation overhead: 26,880 instead of
7,454,720 bytes at 1120×832; 46,080 instead of 16,588,800 bytes at 1920×1080.
This is an allocation-size calculation, not a measured process-memory reduction.

Reproduce with `MACXT_SHARPEN_BENCHMARK=1 swift test -c release --filter webSharpeningBenchmark`.
Four deterministic frames at smoothing 40, seven samples after warmup, median milliseconds:

| Size | Original isolated run | Rolling rows | Confirmation |
| --- | --- | --- | --- |
| 1120×832 | 37.253 | 32.468 | 32.275 |
| 1920×1080 | 71.962 | 74.314 | 72.337 |

A separate original run alongside the full test suite measured 41.438/82.461 ms,
showing run-to-run variation. Retained for bounded scratch memory and the smaller
frame improvement; no 1920×1080 speedup is claimed (isolated results were slightly
slower). No guest throughput, CPU utilization or power savings were measured.
Checksums remain 15389010899795760164 and 8663531160614944970, pinned in the benchmark.
Reference tests cover zero dimensions, single rows/columns, three-row ring wraparound,
random RGB/alpha, trailing bytes, copy independence, tie-breaking and smoothing endpoints.
Debug/Release package tests and the Release MacXT product build passed.
### Sparse browser updates

Column-bound discovery reuses the existing changed-row classification, skipping
unchanged rows inside a band. Rectangle payloads still include those rows; scrolling
uses the classification for the selected shift. No wire-format change is intended.

Reproduce with `MACXT_SPARSE_BENCHMARK=1 swift test -c release -Xswiftc -enable-testing --filter webSparseUpdateBenchmark`.
The workload alternates two 1120×832 frames, with one changed byte at the middle
column every eighth row. Seven samples of 100 updates follow warmup; medians in ms:

| Depth | Original | Changed-row scan | Confirmation |
| --- | --- | --- | --- |
| 256 colors | 43.706 | 9.746 | 9.754 |
| True color | 170.374 | 34.356 | 34.287 |

A second original run measured 43.561/170.339 ms. This sparse workload uses about
78%/80% less elapsed time; it is not a claim about dense updates, guest throughput,
CPU utilization or power. Combined forward/backward packet checksums remain
7650190190836670304 and 4215821728691200792, pinned to the original implementation.
Every timed packet is checked after timing against the warmed forward/backward packet.
Regression tests reconstruct sparse frames across all five depths, widths 1/7/65,
and changed-row spacings 1/7/8/9/47/48, checking unchanged rows within each payload.
Existing scrolling tests, Debug/Release package suites, the enabled benchmark,
source analysis and the Release MacXT product build passed. Real-guest validation
and root integration tests were not rerun.



See `../README.md` for how the packages fit together and how to move a module.
