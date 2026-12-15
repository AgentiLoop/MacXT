# NetInfo response serialization — cycle 41

`Sources/UserModeNetwork/NetInfo.swift:9–28` appends XDR words directly from their
big-endian byte view, and opaque fields directly from a byte collection followed
by zero padding. Strings pass their UTF-8 view rather than first allocating an
array. This removes explicit per-word arrays, UTF-8 staging arrays and padded
payload concatenations. The collection path serves both array payloads and string
views; no new public API, cache or unsafe pointer lifetime is introduced. The
writer remains reference-based and still assembles procedure/header/record buffers
separately. This does not claim allocation-free RPC handling.

Request parsing, directory contents, dispatch and record consumption are unchanged.
The prior request-slice experiment is separate; it was not repeated here.

## Correctness and benchmark

`Tests/UserModeNetworkTests/NetInfoWriterTests.swift:5–54` independently constructs
expected replies for WHOAMI, NetInfo READ, indirect CALLIT and binder LISTREG.
It covers empty strings, each padding residue, multi-byte UTF-8, a 257-byte name,
retained replies/input, mutation of a later reply and an incomplete TCP-record tail.
The fixtures passed against the original writer before the implementation changed.

Run from the repository root:

```
MACXT_NETINFO_WRITER_BENCHMARK=1 swift test --package-path Packages/MacXTServices -c release --filter netInfoWriterBenchmark
```

The benchmark at lines 56–92 cycles through those four requests 4096 times per
sample, using 4- and 257-byte machine names. Each case has one warm-up and seven
measured samples, either individual calls retaining replies or one TCP record
batch. Server/fixture/expected-output construction, output-list reservation,
verification and destruction are outside timing. Serialization and retained-output
appends are timed; every resulting byte is checked afterward. TCP input consumption
is also checked. Runs were separate from other tests, not isolated from host activity.

| Machine-name bytes | Mode | Baseline median ms | Candidate ms | Confirmation ms |
| ---: | --- | ---: | ---: | ---: |
| 4 | Individual | 3.586083 | 1.479125 | 1.407792 |
| 4 | TCP batch | 3.684000 | 1.532167 | 1.471417 |
| 257 | Individual | 3.869333 | 1.587083 | 1.479292 |
| 257 | TCP batch | 4.076833 | 1.695875 | 1.654250 |

These are synthetic response workloads, not network-throughput, guest-boot,
CPU/power or whole-emulator improvements. Allocation counts and process-memory
changes were not measured. All writer changes were measured together. Actual guest
request frequency and end-to-end impact remain unknown. Do not repeat this
experiment without new evidence.

## Validation

Services Debug and Release passed all three reported test runs (15, 13 and 20 tests;
opt-in benchmarks disabled). The enabled writer benchmark passed separately.
All 397 reported root Release tests passed; the Release MacXT product built;
both changed Swift files passed analysis. Logs: `/tmp/macxt-c41-*.log`.
The test fixture initially needed a closing parenthesis and an explicit byte-array
type; both were fixed before the passing baseline.

Commits: `77e8c0f` tests/baseline, `90ad3c4` implementation.
