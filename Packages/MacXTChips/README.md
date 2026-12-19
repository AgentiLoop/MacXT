# MacXTChips

Standard (non-NeXT) chips and the SCSI target layer, each usable on its own.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTChips | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `OpticalECC` | `OpticalECC/` | The check bytes of an optical storage processor block (Reed-Solomon, 36 x 36) | — | — |
| `Z8530` | `Serial/` | Zilog Z8530 serial communications controller (SCC) | — | — |
| `MC68HC68T1Clock` | `Clock/` | Motorola MC68HC68T1 real-time clock with 32 bytes of RAM, and what NeXT's ROM keeps in them (the NVRAM a machine starts with) | — | — |
| `Intel82077` | `Floppy/` | Intel 82077 floppy disk controller with one image-backed drive or with none, and the register NeXT's boards put beside it | — | `EmulatorMedia` (MacXTHost) |
| `NCR53C90SCSI` | `SCSI/` | NCR 53C90A SCSI controller (ESP) as initiator, with the two registers NeXT's boards put beside it | `SCSITargetKit` | — |
| `SCSITargetKit` | `Storage/` | SCSI-2 target command layer: disk, writable disk, CD-ROM drive | — | `EmulatorMedia` (MacXTHost) |
| `MB8795Ethernet` | `Ethernet/` | Fujitsu MB8795 Ethernet controller | — | — |
| `Bt463RAMDAC` | `RAMDAC/` | Brooktree Bt463 RAMDAC host register interface | — | — |

## Follow-up ticket: simplify module and import names

* [ ] Rename library products, Swift targets, and source/test module directories to match the short folder names above.
* [ ] Update dependent package manifests, imports, tests, scripts, and documentation together.
* [ ] Verify the MacXT build and affected package tests before completing the migration.

This change only renames the outer folders; existing module, product, API, and import names remain unchanged.

Package dependencies: `MacXTHost`.

Used by other packages: `OpticalECC` by `NeXTOpticalController`, `Z8530` by `NeXTSerial`, `Intel82077` and `MB8795Ethernet` by `NeXTDMA` (all MacXTBoard); `Bt463RAMDAC` by `NeXTdimension` (MacXTDimension); `MB8795Ethernet` by `UserModeNetwork` (MacXTServices) and `LANBridge` (MacXTPlus). The machine (MacXTMachine) uses `Bt463RAMDAC`, `Intel82077`, `MB8795Ethernet`, `MC68HC68T1Clock`, `NCR53C90SCSI` and `SCSITargetKit`; the app (MacXTCore) uses `Intel82077`, `MB8795Ethernet`, `MC68HC68T1Clock` and `SCSITargetKit`.

## Tests

`swift test` in this folder runs the tests of every module here; `swift test --filter <Module>Tests`
runs one module's.

## Performance

Opt-in benchmarks (release build, checksums must not change):

```
MACXT_SCSI_BENCHMARK=1 swift test -c release --filter Benchmark
```

| Benchmark | Before | After | What changed |
| --- | --- | --- | --- |
| SCSI READ(10) 64 KiB ×20,000 | 43 ms | 43 ms | Memory-copy bound; unchanged |
### Ethernet receive-filter follow-up

Receive filtering checks disabled and promiscuous modes before comparing destination
addresses. Broadcast and own-address matches also return without subsequent comparisons.
The six-byte minimum, variant-specific mode semantics, DMA padding and scheduling remain
covered through the public controller interface.

Run `MACXT_ETHERNET_FILTER_BENCHMARK=1 swift test -c release --filter receiveFilterBenchmark`.
Local medians of seven samples, each processing 100,000 supplied 60-byte own-address
frames through controller I/O with a synthetic network and DMA sink:

| Variant / mode | Baseline | Candidate | Confirmation |
| --- | --- | --- | --- |
| Classic / disabled | 1.988 ms | 0.717 ms | 0.729 ms |
| Classic / promiscuous | 6.776 ms | 5.395 ms | 5.370 ms |
| Classic / normal | 6.883 ms | 6.691 ms | 6.755 ms |
| Turbo / disabled | 0.692 ms | 0.715 ms | 0.696 ms |
| Turbo / promiscuous | 5.356 ms | 5.347 ms | 5.290 ms |
| Turbo / own-address enabled | 6.180 ms | 6.103 ms | 5.960 ms |

The substantial measured gains are in classic disabled and promiscuous modes; no
material improvement is claimed for the other cases. These are microbenchmarks, not
network-throughput, guest CPU-utilization or power measurements. Benchmarks assert
received frame/byte totals and final packet contents. Regression tests compare an
independent predicate across all 256 receive modes on both variants, short frames,
broadcast, multicast groups, each differing destination lane, five-byte matching,
and short/full-size padding; they also check interrupts and scheduling.
Debug/Release Chips tests, enabled benchmark assertions, source analysis and the root
Release MacXT product build passed. No live emulator or guest disk was modified.



### SCC inline-channel storage experiment — cycle 24

The retained regression checks that copying an SCC with a selected register preserves
independent register selection, channel registers, receive flags and pending interrupts;
resetting channel A in the copy leaves channel B and the original chip intact
(Serial/Tests/Z8530Tests/SCCPerformanceTests.swift:54–81).

The new opt-in `serialCopyMutationBenchmark` copies a configured chip 200,000 times,
mutates alternating channels, reads both channels and checks the original's interrupt
state. One warm-up precedes seven measured samples; checksum is 32693856. The existing
loopback benchmark runs 1,000,000 send/read pairs with checksum 127493856 (five samples,
no separate warm-up). Run them separately to avoid concurrent benchmark interference:

```
MACXT_SCC_COPY_BENCHMARK=1 swift test -c release --filter serialCopyMutationBenchmark
MACXT_SCC_BENCHMARK=1 swift test -c release --filter serialLoopbackBenchmark
```

Local Release medians in milliseconds:

| Workload | Original array | Two fields, getter | Two fields, borrowing accessor | Restored array |
| --- | ---: | ---: | ---: | ---: |
| Copied-chip mutation | 6.573 | 1.329 | 2.815 | 7.178 |
| In-place loopback | 3.630 | 4.889 | 9.505 | 3.797 |

Both trials stored the channels directly in the SCC instead of an array and yielded
the chosen field for mutation. They improved the copy-heavy synthetic workload but
regressed loopback. Neither was retained; production SCC.swift was restored exactly.
No guest workload frequency, whole-emulator speedup or CPU/power benefit is established.
Do not repeat these two storage/accessor trials without a new workload or design.

Final Chips Debug/Release suites passed (31 discovered tests across seven suites,
optional benchmarks disabled); both benchmarks passed separately. All 396 root Release
tests passed, the Release MacXT product built, and test source analysis found no issues.
Regression/benchmark commit: `339cb94`. Logs: `/tmp/macxt-c24-{baseline,before-copy,before-loop,after-copy,after-loop,borrow-copy,borrow-loop,restored-copy,restored-loop,restored-release,debug,root,app}.log`.
### ESP — re-derived, December 2026

The module was written again from NCR's data manual and the guests' register traffic
(`SCSI/CLEANROOM_SPEC.md`); the inline FIFO storage of cycle 30 and its array-oracle test went
with the earlier code. The FIFO is an array of at most sixteen bytes; it is written and read a
few bytes a SCSI command (the command's bytes in, status and message out) and takes no part
in DMA transfers. OPENSTEP 4.2 from the hard disk, 600 million instructions on the NeXTcube,
three alternated runs each: 47.1 to 47.2 million instructions a second against 44.9 before.

```
MACXT_ESP_FIFO_BENCHMARK=1 swift test -c release --filter espFIFOBenchmark
```

### Floppy — re-derived, December 2026

The module was written again from Intel's data sheet and the guests' register traffic
(`Floppy/CLEANROOM_SPEC.md`); the inline command storage of cycle 32, its test of all 256
command bytes and its benchmark went with the earlier code. A command's bytes are an array of
at most nine, written once a command; no measurement of it was made.

### Direct MODE SENSE response assembly — cycle 33

`Storage/Sources/SCSITargetKit/SCSITarget.swift:219–279` now validates the page,
calculates the response size, and writes descriptor/page fields into one zero-filled
array. It no longer constructs and concatenates separate arrays for each page and
integer field. The prior private `modePage` builder was removed. Final allocation
length truncation and conversion to reply `Data` remain; this is not an allocation-free
path. Page order, field values, write protection and validation precedence are retained.

`Storage/Tests/SCSITargetKitTests/ModeSenseTests.swift:6–64` uses independently laid-out
expected bytes for pages 0, 1, 3, 4 and all-pages, descriptor enabled/disabled, both
accepted page controls, and every allocation length 0...255. Fixtures include read-only
disks of 1/129 blocks, a removable CD-ROM and a temporary writable disk. It checks
unsupported pages, rejected controls, empty-drive error precedence, malformed fields
and retained reply independence. Large-capacity descriptor saturation and multi-byte
cylinder boundaries are not covered by this new matrix.

Run from the package directory:

```
MACXT_MODE_SENSE_BENCHMARK=1 swift test -c release --filter modeSenseAssemblyBenchmark
```

The benchmark (`ModeSenseTests.swift:66–89`) executes 32,768 commands per sample and
retains their reply data, using one warm-up and seven measured samples. Target setup,
command creation, reply-array reservation, full-byte checks and reply destruction are
outside the timer; command execution and reply retention are inside. Every retained
reply matches the independent expected bytes. Runs were isolated from suites, not all
host activity. Local Release medians in milliseconds:

| Page | Allocation | Original | Direct assembly | Confirmation |
| --- | ---: | ---: | ---: | ---: |
| Format (3) | 4 | 14.892 | 3.432 | 3.492 |
| Format (3) | 255 | 14.894 | 3.201 | 3.159 |
| Geometry (4) | 4 | 12.087 | 3.237 | 3.258 |
| Geometry (4) | 255 | 11.915 | 3.093 | 3.040 |
| All (63) | 4 | 20.450 | 3.976 | 3.896 |
| All (63) | 255 | 20.814 | 3.723 | 3.529 |

This is a synthetic repeated management-command workload, not disk throughput,
guest boot time, whole-emulator speed, CPU/power or process-memory measurement.
It does not establish how frequently guests issue MODE SENSE. No guest disks or
running emulator were used for validation.

Chips Debug/Release suites, separately enabled benchmark, all 397 reported root
Release tests, Release MacXT product build and analysis of both changed Swift files
passed. Commits: `47cb70c` coverage/baseline, `8a249e8` implementation. Logs:
`/tmp/macxt-c33-*.log`. Do not repeat this assembly experiment without new evidence.




See `../README.md` for how the packages fit together and how to move a module.
