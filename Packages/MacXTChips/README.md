# MacXTChips

Standard (non-NeXT) chips and the SCSI target layer, each usable on its own.

One Swift package with one target and one library product per module. Every module keeps
its own folder with its sources, tests and documents (`CLEANROOM_SPEC.md`, `NOTICE.md`,
`LICENSE`, `PROVENANCE.json`, `EXTRACTION.json`); module names and `import` lines are
the same as when each was a package of its own.

## Modules and what they depend on

| Module | Folder | What it is | Depends on, in MacXTChips | Depends on, other packages |
| --- | --- | --- | --- | --- |
| `Z8530` | `Z8530/` | Zilog Z8530 serial communications controller (SCC) | — | — |
| `MC68HC68T1Clock` | `MC68HC68T1Clock/` | Motorola MC68HC68T1 real-time clock with 32 bytes of RAM | — | — |
| `Intel82077` | `Intel82077/` | Intel 82077 floppy disk controller with one image-backed drive | — | `EmulatorMedia` (MacXTHost) |
| `NCR53C90SCSI` | `NCR53C90SCSI/` | NCR 53C90/53C90A SCSI controller (ESP) and board SCSI DMA bytes | `SCSITargetKit` | — |
| `SCSITargetKit` | `SCSITargetKit/` | SCSI-2 target command layer: disk, writable disk, CD-ROM drive | — | `EmulatorMedia` (MacXTHost) |
| `MB8795Ethernet` | `MB8795Ethernet/` | Fujitsu MB8795 Ethernet controller | — | — |
| `Bt463RAMDAC` | `Bt463RAMDAC/` | Brooktree Bt463 RAMDAC host register interface | — | — |
| `OpticalECC` | `OpticalECC/` | Cross-interleaved Reed-Solomon code for magneto-optical sectors | — | — |

Package dependencies: `MacXTHost`.

Used by other packages: `NeXTDMA` (MacXTBoard), `NeXTOpticalController` (MacXTBoard), `NeXTdimension` (MacXTDimension), `UserModeNetwork` (MacXTServices). The MacXT app uses every module.

## Tests

`swift test` in this folder runs the tests of every module here; `swift test --filter <Module>Tests`
runs one module's.

## Performance

Opt-in benchmarks (release build, checksums must not change):

```
MACXT_ECC_BENCHMARK=1 MACXT_SCSI_BENCHMARK=1 swift test -c release --filter Benchmark
```

| Benchmark | Before | After | What changed |
| --- | --- | --- | --- |
| Reed–Solomon sector encode ×5,000 | 124 ms | 29.4 ms | Remainder in four locals; doubled power table, no modulo |
| Reed–Solomon clean decode ×5,000 | 80.3 ms | 27.4 ms | One Horner pass for all four syndromes |
| Reed–Solomon two-error decode ×5,000 | 81.2 ms | 27.7 ms | Same |
| SCSI READ(10) 64 KiB ×20,000 | 43 ms | 43 ms | Memory-copy bound; unchanged |

See `../README.md` for how the packages fit together and how to move a module.
