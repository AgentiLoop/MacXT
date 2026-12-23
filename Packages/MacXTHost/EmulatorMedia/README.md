# Raw Mode 1 CD extraction (cycle 39)

## Design

`RawSector` (since December 2026 in `Sources/EmulatorMedia/DeviceStore.swift`) separates positioned raw-sector reads
from payload decoding. Decoding allocates exactly the requested output length and
copies each intersecting payload run directly into it. It no longer assembles a
full cooked-sector buffer and then copies a subrange. Sync bytes and Mode 1 are
still checked in every supplied sector before a result is returned.

The decoder is internal for deterministic tests; the public Media API is unchanged.
Its caller supplies whole 2352-byte sectors and a valid payload range. Truncated
reads still fail in the descriptor layer before decoding. The decoder does not add
an independently validated arbitrary-byte-input API. Pointer scopes stay inside
Foundation buffer closures; a copy is performed only for a nonempty intersection.

The raw input allocation and positioned I/O are unchanged. Output initialization
still occurs. This is an assembly redesign, not a raw-device throughput claim.

## Coverage

`Tests/EmulatorMediaTests/RawSectorTests.swift:5–60` creates synthetic Mode 1 sectors
with independently accumulated expected payloads. Tests cover every first-sector
byte offset with five lengths, one-byte reads, multiple sectors, empty input,
nonzero Data slice indices, retained output, every sync-byte position in each of
three sectors, invalid mode bytes, and ignored address/trailer bytes.

The tests do not validate physical optical hardware, device geometry/ioctl behavior,
or end-to-end guest CD reads. Existing opt-in raw-CD integration coverage was not
enabled: no raw CD device was supplied. No devices or guest images were modified.

## Benchmark

From the repository root:

```
MACXT_RAW_SECTOR_BENCHMARK=1 swift test --package-path Packages/MacXTHost -c release --filter rawSectorExtractionBenchmark
```

`RawSectorTests.swift:62–86` retains 1024 decoded outputs per sample, one warm-up
plus seven measured samples. Input construction, output-array capacity reservation,
byte-for-byte verification and destruction are outside timing. Decoder allocation,
validation, copying and output appends are inside. Runs were separate from suites,
not isolated from other host activity.

| Bytes requested | Sectors supplied | Baseline median ms | Candidate ms | Confirmation ms |
| ---: | ---: | ---: | ---: | ---: |
| 1 (offset 1023) | 1 | 0.174667 | 0.014208 | 0.015208 |
| 2048 (offset 0) | 1 | 0.221708 | 0.082917 | 0.083333 |
| 65534 (offset 1) | 32 | 5.000958 | 1.929417 | 1.997000 |

These synthetic decoding results exclude descriptor reads, device latency and guest
execution. No whole-emulator, boot, CPU/power or process-memory improvement is
established. Do not repeat this experiment without new evidence.

Host Debug/Release suites passed (25 media tests reported, including the skipped
benchmark; 9 display; 18 audio; plus the child test). The enabled benchmark passed
separately. All 397 reported root Release tests, Release MacXT product build and
both changed Swift file analyses passed. Logs: `/tmp/macxt-c39-*.log`.

Commits: `d5e1341` test seam preserving the old algorithm, `32f5351` regression
coverage/baseline benchmark, `1fc5b45` direct assembly.
