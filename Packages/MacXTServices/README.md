# MacXTServices

**Based on [Previous NeXT Emulator](https://previous.nextcommunity.net/).**

Mac-side network services on the guest's private network.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTServices | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `UserModeNetwork` | `UserModeNetwork/` | Unprivileged user-space NAT network for the emulated Ethernet | — | — |

`GuestBrowserHost` and `PostScriptPrinting` moved to [`../MacXTPlus`](../MacXTPlus/README.md),
with MacXT's other own additions. Their benchmark notes below are kept as
written; run them from `../MacXTPlus` now.

Package dependencies: none. The module owns its frame queue; MacXTCore connects
its public frame methods to the Ethernet controller's `NetworkAttachment` protocol.

Used by other packages: MacXTPlus (`GuestBrowserHost`, `PostScriptPrinting`, `SystemInfoHost`) and the app (MacXTCore). The machine (MacXTMachine) does not use it.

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

### TCP send-buffer consumption

TCP flows now retain unacknowledged bytes as an advancing slice rather than moving
all remaining bytes on every ACK. Sending offsets are relative to the slice's
start. A drained buffer releases its storage; a nonempty buffer is compacted after
at least 64 KiB and at least half of its indexed extent have been consumed.
This amortizes explicit prefix copies while avoiding indefinite retention of a
large consumed prefix. It does not impose a new limit on service response sizes,
and no process-memory reduction has been measured.

Implementation: `Outbox` (`UserModeNetwork/Sources/UserModeNetwork/Outbox.swift`, since December 2026).
Root coverage: `Tests/MacXTTests/NetworkTests.swift:446–509`, including refill with
unacknowledged bytes, drain/refill, and fast retransmit following a partial ACK
that crosses the compaction threshold. Existing socket timeout, FIN and service
callback tests also passed.

From the repository root, reproduce with:

```
MACXT_TCP_BENCHMARK=1 swift test -c release --filter networkTCPBufferBenchmark
```

Each size uses a fresh in-process service connection for each of eight transfers:
one warmup and seven measured samples. MSS is 1460 and the advertised window is
65,535 bytes. Handshake and payload setup are excluded; packet handling, per-packet
checksum validation, receiver accumulation and the final queue barrier are timed.
Every transfer is checked byte-for-byte after timing. Runs were isolated from other
test suites, not from all host activity.

| Response bytes | Original median ms | Advancing slice ms | Confirmation ms |
| --- | --- | --- | --- |
| 65,536 | 0.485 | 0.506 | 0.456 |
| 1,000,000 | 12.915 | 6.065 | 5.861 |
| 4,000,000 | 124.265 | 24.747 | 24.379 |

The large-response synthetic transfers improved substantially; the 64-KiB result
varies and establishes no improvement. These are in-process service transfers,
not external socket throughput, real-guest speed, CPU utilization or power data.
The benchmark is at `Tests/MacXTTests/NetworkTests.swift:511–535`.

Validation: Services Debug/Release suites, targeted root TCP Debug tests, all
397 reported root Release tests (opt-ins disabled), separately enabled Release
benchmark runs, source analysis and the Release MacXT product build passed.
Local logs: `/tmp/macxt-c26-*.log`. No real guest or guest disk was modified.


### Fragmented LPD upload ownership

The LPD body phase now holds a queue-confined upload reference, rather than a
value copied out of the phase and written back for every received fragment.
Its mutable `Data` stays on the upload while bytes arrive. This removes the
phase's competing value during append without exposing shared mutable state
outside the service queue. File validation, size limits, reply timing, aborts
and submission behavior are unchanged; JetDirect is not modified.

Implementation: `PostScriptPrinting/Sources/PostScriptPrinting/PostScriptPrinting.swift:61–73,144–148`.
Regression and benchmark: `PostScriptPrinting/Tests/PostScriptPrintingTests/PostScriptPrintingTests.swift:179–235`.
Coverage includes binary document bytes, both file orders, one-byte/1460-byte/
64-KiB fragments (including nonzero Data indices), retained input fragments,
abort followed by a replacement document, exact submission bytes and ACKs.
Existing malformed/truncated/disconnected jobs and token-limit tests also pass.

From this package directory:

```
MACXT_LPD_BENCHMARK=1 swift test -c release --filter fragmentedUploadBenchmark
```

Each size/chunk pair uses eight fresh mock-backed services: one warmup and seven
measured transfers. Setup and fragmentation are outside the timer. The timer
includes synchronous `received` calls, parsing, accumulation, replies and mock
submission; byte equality and reply assertions, close and cleanup are excluded.
The mock does not invoke the final submission callback. No `lp` process or actual
printer is used. Runs were separate from other suites, not all host activity.

| Document bytes | Chunk bytes | Original median ms | Reference upload ms | Confirmation ms |
| --- | --- | --- | --- | --- |
| 65,536 | 1,460 | 0.054000 | 0.015417 | 0.013208 |
| 65,536 | 65,536 | 0.006750 | 0.006500 | 0.005625 |
| 1,000,000 | 1,460 | 35.343125 | 0.106667 | 0.120792 |
| 1,000,000 | 65,536 | 0.758083 | 0.022042 | 0.019833 |
| 4,000,000 | 1,460 | 189.407375 | 0.489917 | 0.544958 |
| 4,000,000 | 65,536 | 4.721083 | 0.308000 | 0.325708 |

Large fragmented transfers improved substantially in this synthetic receive
workload. The shortest cases take only microseconds; no meaningful improvement
is claimed for the 64-KiB document/64-KiB chunk case. These are not measurements
of real-guest printing, network throughput, CUPS, CPU, power or process memory.

Validation: Services Debug/Release suites (8 network, 13 printing and 16 browser
reported tests, opt-in benchmarks disabled), separately enabled benchmark,
397 reported root Release tests, Release MacXT build and both changed Swift
files' source analysis passed. Logs: `/tmp/macxt-c27-*.log`.


### Browser command batch framing

Browser ingress now walks complete messages with a cursor and removes the consumed
prefix once per received fragment, instead of shifting the remaining bytes after
every command. Length decoding is relative to the cursor. Incomplete suffixes stay
buffered; invalid input discards the remaining batch as before. Each delivered
message still owns an independent array for asynchronous main-queue handling.

Implementation: `GuestBrowserHost/Sources/GuestBrowserHost/WebBrowserHost.swift:48–96`.
Coverage: `GuestBrowserHost/Tests/GuestBrowserHostTests/BrowserFramingTests.swift:5–55`.
Tests cover all command types, every two-fragment split of a mixed stream, empty
fragments, file cancellation and empty files, a 100,000-byte binary file, nonzero
Data indices, retained messages, invalid suffix recovery and drain/refill.

From this package directory:

```
MACXT_FRAMING_BENCHMARK=1 swift test -c release --filter browserFramingBenchmark
```

The benchmark at `BrowserFramingTests.swift:57–85` delivers 65,536 commands per
sample through the same synchronous consumer used by `received`. Every sample
uses a fresh service. Seven measured samples follow one warmup. Input construction,
fragmentation, service construction, output capacity reservation and exact message
checks are excluded; appending input, framing, message allocation and collecting
messages are included. Main-queue dispatch, WebKit and actual networking are not
measured. Runs were separate from suites, not from all host activity. Baseline is
the extracted consumer before the cursor change.

| Command bytes | Fragment bytes | Original median ms | Cursor ms | Confirmation ms |
| --- | --- | --- | --- | --- |
| 1 | 1,460 | 2.912 | 2.060 | 2.185 |
| 1 | 65,536 | 22.410 | 2.097 | 2.237 |
| 1 | entire stream (65,536), repeated case | 21.622 | 2.090 | 2.318 |
| 7 | 1,460 | 3.935 | 2.962 | 3.213 |
| 7 | 65,536 | 21.527 | 3.022 | 3.117 |
| 7 | entire stream (458,752) | 210.428 | 2.966 | 3.197 |

The largest coalesced case deliberately stresses repeated prefix movement; it is
not representative of ordinary interactive traffic. No real-guest latency, browser
rendering, CPU, power or process-memory improvement is claimed. Existing file-size
acceptance and asynchronous per-message scheduling are unchanged by this work.

Validation: Services Debug/Release suites, separately enabled benchmark, all 397
reported root Release tests, Release MacXT product build and analysis of both changed
Swift files passed. Logs: `/tmp/macxt-c28-*.log`. No guest disk or running emulator
was modified.


### Outbound IP frame assembly

Ethernet assembly now reserves the final frame capacity and appends the IP header
and payload slice separately. This removes the intermediate `header + piece`
array while keeping the existing header encoder, checksum, fragment boundaries,
padding, queue limit and independently owned output frames. ARP uses the same
assembler with its existing payload and destination MAC.

Implementation: `UserModeNetwork/Sources/UserModeNetwork/UserNetwork.swift:192–217`.
Regression: `UserModeNetwork/Tests/UserModeNetworkTests/IPEmissionTests.swift:5–58`.
An independent byte encoder checks every output byte, including checksum, fragment
offsets, flags, addresses and padding. Cases cover empty payloads, Ethernet padding
boundaries, 1,480-byte fragment boundaries, 65,515-byte payloads, retained outputs,
explicit/default destinations, two protocol values, the 512-frame queue limit and
identification wraparound (including IDs consumed by dropped frames).

From this package directory:

```
MACXT_IP_EMISSION_BENCHMARK=1 swift test -c release --filter ipEmissionBenchmark
```

The benchmark at `IPEmissionTests.swift:60–88` uses 4,096 datagrams per sample,
a fresh network for each sample, one warmup and seven measurements. The timer runs
inside the network queue and includes IP/frame construction, locked enqueue/dequeue
and retaining every output frame. Fixture/reference construction, network setup,
output capacity reservation, exact byte comparisons and shutdown are excluded.
Each datagram is drained immediately, avoiding queue drops. The 8,192-byte case
produces six fragments per datagram. Runs are separate from other test suites,
not all host activity; no sockets or real guest are involved.

| IP payload bytes | Original median ms | Direct assembly ms | Confirmation ms |
| --- | --- | --- | --- |
| 32 | 1.857 | 1.675 | 1.646 |
| 1,460 | 2.010 | 1.710 | 1.686 |
| 8,192 | 11.867 | 9.814 | 9.394 |

These are synthetic emission/drain measurements, not real-network throughput,
whole-emulator CPU, power or process-memory measurements. Header construction
still uses temporary arrays; this change does not claim allocation-free encoding.

Validation: Services Debug/Release suites, the separately enabled benchmark, all
397 reported root Release tests, Release MacXT build and source analysis of both
changed Swift files passed. Logs: `/tmp/macxt-c29-*.log`.


### NetInfo request slices — cycle 31

The XDR reader now retains bounded slices of the original request rather than
copying authentication fields, remaining arguments and nested CALLIT arguments
into intermediate arrays. TCP record parsing also passes a slice rather than
copying each complete call. Slice indices remain absolute; opaque padding advances
relative to the field length, not the backing array's alignment. Replies remain
independently owned arrays, and the existing array-taking entry point is preserved.
Implementation: `UserModeNetwork/Sources/UserModeNetwork/NetInfo.swift:43–67,145–173,294`.

`UserModeNetwork/Tests/UserModeNetworkTests/NetInfoReaderTests.swift:30–54` checks
independently encoded direct/indirect replies, authentication sizes 0 through 4096
at selected boundaries, over-limit rejection, truncated input, retained input and
nonzero record offsets. The existing acceptance of missing final opaque padding
is deliberately preserved, not tightened as an unrelated protocol change.
Existing NetInfo domain, malformed-record and partial-batch tests also pass.

From this package directory:

```
MACXT_NETINFO_READER_BENCHMARK=1 swift test -c release --filter netInfoReaderBenchmark
```

The benchmark (`NetInfoReaderTests.swift:56–92`) handles 4,096 requests per sample,
with one warmup and seven measured samples. Both credential and verifier have the
listed size. Direct calls use NULL; indirect calls use CALLIT/binder GETREGISTER.
Single-call mode retains each reply; batch mode parses one coalesced record stream.
Fixture construction, capacity reservation, exact output comparisons and output
destruction are outside the timer; parsing, reply construction/retention and batch
buffer consumption are inside. Runs were separate from suites, not all host work.

| Auth bytes each | Call | Mode | Original ms | Slices ms | Confirmation ms |
| ---: | --- | --- | ---: | ---: | ---: |
| 0 | Direct | Single | 1.084 | 1.067 | 1.110 |
| 0 | Direct | Batch | 1.404 | 1.280 | 1.337 |
| 0 | Indirect | Single | 2.508 | 2.236 | 2.305 |
| 0 | Indirect | Batch | 2.875 | 2.470 | 2.534 |
| 256 | Direct | Single | 1.330 | 1.095 | 1.127 |
| 256 | Direct | Batch | 1.752 | 1.372 | 1.383 |
| 256 | Indirect | Single | 2.789 | 2.246 | 2.308 |
| 256 | Indirect | Batch | 3.269 | 2.513 | 2.579 |
| 4096 | Direct | Single | 1.685 | 1.084 | 1.128 |
| 4096 | Direct | Batch | 3.234 | 2.195 | 2.458 |
| 4096 | Indirect | Single | 3.016 | 2.216 | 2.318 |
| 4096 | Indirect | Batch | 4.608 | 3.241 | 3.454 |

No improvement is established for empty-auth single direct calls. Large-auth and
coalesced batches are synthetic stress cases, not measured guest traffic. There
is no boot-time, real-network, CPU, power or process-memory improvement claim.
The reader's slices remain local to synchronous reply generation; output encoding
and string decoding still allocate. This does not make the server allocation-free.

Validation: Services Debug/Release suites, separate benchmark, all 397 reported
root Release tests, Release MacXT build and analysis of both Swift files passed.
Commits: `8fad339` regression/benchmark, `232254a` reader. Logs: `/tmp/macxt-c31-*.log`.




See `../README.md` for how the packages fit together and how to move a module.
