# SSD image cache — option 1 (removed)

**Removed, December 2026.** The app had already dropped the menu item and `--ssd`; the
`Media.Backend.solidState` cache behind it is now gone too. What follows is the record of
what it was and how it measured.

This is an opt-in host-side disk-image backend. NeXT continues to use its existing
SCSI disk driver and controller interface. It is **not** a new SCSI-free guest
driver, NVMe emulation, or a new disk-image format.

## Use

In the rebuilt app, enable **Machine > SSD Image Cache (next Start)**, then Start.
The setting is saved with the machine; changing it does not alter an already
running machine. Older saved machines default to the standard backend.

For the windowed command-line launch, add `--ssd` alongside the existing
`--rom` and `--hd` options. Omit `--ssd` to use the standard backend. The separate
windowless launcher has not been changed by this feature.

Existing raw HD images are used unchanged: conversion and an `.ssd` extension
are unnecessary. Make a copy before trying the mode. Shut down inside NeXT before
restarting or switching backends. Writes modify the selected image in place.

## Implementation and safety boundary

- A separate host read cache holds up to 64 pages of 64 KiB (4 MiB of payload).
  Pages are evicted in insertion order. It does not load the entire disk into RAM.
- Writes invalidate overlapping cached pages and use the existing positioned
  write-through path. There is no emulator dirty-write cache or delayed writeback.
  This does not add a power-loss durability guarantee or a new fsync policy.
- Only regular image files are accepted. Raw host devices are not supported in
  SSD mode. Writable images retain the existing exclusive advisory file lock;
  read-only SSD images acquire a shared advisory lock. External programs that
  ignore these locks must not modify or truncate an attached image.
- The original backend remains the default and fallback. SCSI command responses,
  sector sizes, disk labels, guest filesystems and controller timing are unchanged.
- This mode does not require the host image to reside on a physical SSD and does
  not detect the physical storage medium.

## Measurements from this implementation

Release build on the development Mac; these are observations, not speed settings
or promises. The microbenchmark uses a 4 MiB cache-resident workload and six
alternating runs per backend, reporting the upper median elapsed time.

| Read size | Standard | SSD cache | Ratio |
|---|---:|---:|---:|
| 512 bytes | 497.3 MiB/s | 661.5 MiB/s | 1.33× |
| 4 KiB | 3471.4 MiB/s | 4896.3 MiB/s | 1.41× |
| 64 KiB | 19078.2 MiB/s | 40162.4 MiB/s | 2.11× |

These numbers measure host reads, including memory-cache hits, **not guest disk
throughput or physical SSD throughput**. Cold random reads and write-heavy
workloads have not been benchmarked; read-ahead can do extra work on cache misses.
No 10×, 100× or 1000× mode is offered.

Both backends booted disposable copies to the OCR-recognized File Viewer using
the v66 ROM and the non-turbo monochrome machine:

| Guest image | Standard | SSD cache | Instructions for both |
|---|---:|---:|---:|
| NeXTSTEP 3.3 | 12.76 s | 12.44 s | 385 million |
| OPENSTEP 4.2 | 17.83 s | 17.43 s | 510 million |

These are single paired boot checks including screen recognition, not a repeated
boot benchmark. Their small timing differences do not establish a reliable
end-to-end speedup. Original source images were not opened for writing. This is
not a full guest filesystem stress test, reboot-after-save test, or a boot matrix
covering every machine.

## Repeat the tests

- Host package tests: `swift test --package-path Packages/MacXTHost -c release`.
- Host read benchmark: set `MACXT_SSD_BENCH=1` and run the same command with
  `--filter solidStateBackendBenchmark`.
- SCSI parity and saved settings: `swift test -c release --filter solidState`.
- Real boot comparison: set `MACXT_SSD_BOOT_HD` to the source image and
  `MACXT_SSD_BOOT_ROM` to the v66 ROM, then run
  `swift test -c release --filter solidStateRealBootComparison`. The test makes
  its own temporary copies, tries both backends, and removes the copies.

Tests cover page boundaries, eviction, short final pages, read-only behavior,
range rejection, write invalidation, persistence and reopening, lock conflicts,
SCSI command/data parity, settings persistence, and old-settings defaults.
