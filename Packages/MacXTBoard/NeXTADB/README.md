# ADB inline register banks

## Design (cycle 38)

`Sources/NeXTADB/ADB.swift:43–52` replaces an 18-word heap array with separate
inline `SIMD8<UInt32>` control and `SIMD2<UInt32>` data banks. Hardware slot
numbers and public access rules are unchanged; the unused eight-word gap is
not stored. SIMD is used for fixed storage, not vectorized I/O. Copies no longer
share a register allocation or require write-time array detachment.

Element payload is 40 rather than 72 bytes, excluding alignment and allocator
overhead. The controller's inline footprint increases; whole-machine copy costs
and process-memory usage were not measured. The control bank retains two lanes
for write-only command slots, rather than introducing a separate remapping table.

The hardclock and printer implementations were also inspected but left unchanged;
this cycle makes no performance claim for either module.

## Coverage

`Tests/NeXTADBTests/RegisterBankTests.swift:5–33` checks all 65,536 low offsets,
three high offsets, writable register masks, and retained-copy independence.
Lines35–57 check all 256 low-byte control combinations with four interrupt masks,
software-set/acknowledgement, timeout status and preservation of foreign interrupt
bits. Existing `ADBTests.swift:4–42` continues covering page containment and
basic reset/transmit paths. Private unreachable flag combinations are not injected.

## Measurements

From the repository root:

```
MACXT_ADB_BANK_BENCHMARK=1 swift test --package-path Packages/MacXTBoard -c release --filter adbRegisterBankBenchmark
```

`RegisterBankTests.swift:59–95` runs 32,768 rounds per sample: two data writes,
bit-count and interrupt-mask writes, combined reset/transmit, four register reads,
and acknowledgement. Optional snapshots are retained after each round. Each mode
has one warm-up and seven measured samples. Initialization, capacity reservation,
verification and destruction are outside timing; checksum accumulation and snapshot
appends are inside. The checksum is checked against an independent sum and retained
data/status values are checked individually.

| Retained snapshots | Baseline median ms | Candidate ms | Confirmation ms |
| --- | ---: | ---: | ---: |
| No | 0.745625 | 0.574000 | 0.546917 |
| Yes | 1.457792 | 0.597250 | 0.578083 |

These synthetic register workloads ran separately from suites, not isolated from
all host activity. No real-guest throughput, boot, CPU/power or whole-emulator gain
is established. Storage splitting and inline ownership were measured together;
their individual contributions are not established. Do not repeat without new evidence.

Board Debug/Release suites, the separately enabled benchmark, all 397 reported root
Release tests, the Release MacXT product build and both Swift analyses passed.
Commits: `a0da335` tests/baseline; `6f35128` implementation.
Logs: `/tmp/macxt-c38-*.log`. No running-emulator or guest-disk actions were taken.
