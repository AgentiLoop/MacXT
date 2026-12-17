# DMA receive burst batching

## Cycle 36

`Sources/NeXTDMA/SCSIDMA.swift:68–81,116–127` moves a buffered run of whole
words into RAM with one copy and one channel-pointer update, rather than one
copy and update per four bytes. The run is bounded by queued bytes and the
channel limit. SCSI and floppy receive paths share this implementation.

The fast path requires the entire bounded run to fit in RAM. Otherwise the
original word-at-a-time path preserves partial progress, the first failing
address, buffered residual bytes and bus-fault/interrupt behavior. The ordinary
single-word flush still uses the same four-byte operation. Burst scheduling,
chaining and the public API are unchanged.

`Tests/NeXTDMATests/BulkReceiveTests.swift:5–39` checks SCSI start offsets
0/4/8/12, limits 16/32 and thirteen RAM lengths, including incomplete words.
It verifies bytes, untouched tails, retained RAM snapshots, pointers, status,
interrupts and copied residual queues. Lines41–63 check floppy receive at every
RAM length 0...36. Existing SCSIBurstTests also cover compaction, copied flags,
partial fills, chaining and send backpressure.

## Measurement

From the repository root:

```
MACXT_DMA_RECEIVE_BENCHMARK=1 swift test --package-path Packages/MacXTBoard -c release --filter scsiReceiveBulkBenchmark
```

`BulkReceiveTests.swift:65–97` transfers 1 MiB from a synthetic byte provider
through public SCSI DMA receive calls. Each service budget (1/64/128 bursts)
has one warm-up and seven measured samples. Controller/RAM setup, expected
bytes, final assertions and destruction are excluded; byte generation,
service calls, burst collection, RAM writes and interrupt updates are timed.
Every final byte, pointer, CSR, interrupt and empty burst is checked.

| Bursts per service | Original median ms | Candidate ms | Confirmation ms |
| --- | ---: | ---: | ---: |
| 1 | 2.273250 | 2.080167 | 2.036500 |
| 64 | 2.196458 | 1.987708 | 1.964375 |
| 128 | 2.194625 | 1.982583 | 1.959750 |

Runs were separate from suites, not isolated from all host activity. These
measure a synthetic DMA receive path, not disk I/O, ESP protocol, guest execution,
CPU/power or process memory. Send throughput and fault-path performance were not
benchmarked; whole-emulator speedup is not established.

Board Debug/Release suites, separately enabled benchmark, all 397 reported root
Release tests, Release MacXT product build and both changed Swift analyses passed.
Commits: `e5e61a9` tests/baseline; `6386a6e` batching.
Logs: `/tmp/macxt-c36-*.log`. No guest disks or running emulator were changed.
Do not repeat this experiment without new evidence.
