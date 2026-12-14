# MacXTChips

Standard (non-NeXT) chips and the SCSI target layer, each usable on its own.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTChips | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `Z8530` | `Serial/` | Zilog Z8530 serial communications controller (SCC) | — | — |
| `MC68HC68T1Clock` | `Clock/` | Motorola MC68HC68T1 real-time clock with 32 bytes of RAM | — | — |
| `Intel82077` | `Floppy/` | Intel 82077 floppy disk controller with one image-backed drive | — | `EmulatorMedia` (MacXTHost) |
| `NCR53C90SCSI` | `SCSI/` | NCR 53C90/53C90A SCSI controller (ESP) and board SCSI DMA bytes | `SCSITargetKit` | — |
| `SCSITargetKit` | `Storage/` | SCSI-2 target command layer: disk, writable disk, CD-ROM drive | — | `EmulatorMedia` (MacXTHost) |
| `MB8795Ethernet` | `Ethernet/` | Fujitsu MB8795 Ethernet controller | — | — |
| `Bt463RAMDAC` | `RAMDAC/` | Brooktree Bt463 RAMDAC host register interface | — | — |

## Follow-up ticket: simplify module and import names

* [ ] Rename library products, Swift targets, and source/test module directories to match the short folder names above.
* [ ] Update dependent package manifests, imports, tests, scripts, and documentation together.
* [ ] Verify the MacXT build and affected package tests before completing the migration.

This change only renames the outer folders; existing module, product, API, and import names remain unchanged.

Package dependencies: `MacXTHost`.

Used by other packages: `NeXTDMA` (MacXTBoard), `NeXTdimension` (MacXTDimension), `UserModeNetwork` (MacXTServices). The MacXT app uses every module.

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



See `../README.md` for how the packages fit together and how to move a module.
