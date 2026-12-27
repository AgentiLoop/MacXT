# MacXTMachine compatibility review and publication

## Scope and references

A bounded comparison of machine integration, not a full function-by-function audit or
an originality certification. MacXT_pre2 is the preferred behavioral reference.
The comparison examined interrupt priority/masking, SCR2 RTC control, reset state,
ROM decode and scheduling architecture. Device implementations belong to other packages.

References used:
- Previous upstream SVN trunk, repository revision 1897 (trunk last changed r1891):
  `src/sysReg.c`, `src/cpu/memory.c`, `src/cycInt.c`.
- Local MacXT_pre2: `Sources/NeXTHardware/Devices/InterruptController.swift`,
  `SystemControlRegisters.swift`, `NeXTMotherboard+DeviceRegisters.swift`,
  `NeXTMotherboard.swift`, and `EventScheduler.swift`.
- Current machine package source and its Release tests.

## Changes

1. **Serial interrupt mask bypass.** MacXT masked every pending source. Pre2 explicitly
   exempts bit 17 and documents the NeXTSTEP kernel evidence
   (`InterruptController.swift:60–65,101–106`). Previous also forces this bit through its
   mask-write handling (`sysReg.c:590–607`), but forces additional bits not adopted here.
   MacXT now applies only pre2's serial exception (`Sources/MacXTMachine/BoardRegisters.swift:180–184`).
   A regression failed on both ordinary and turbo boards before the fix, then passed.
   The package and root priority oracles were updated to this contract.

2. **ROM mirroring.** MacXT restricted decode to two 128 KiB ranges. Pre2 repeats the
   image across the initial two 16 MiB windows (`NeXTMotherboard.swift:314–321`). Previous
   masks ROM accesses (`memory.c:286–302`) and maps 16 MiB windows (`memory.c:1076–1080`).
   Adopted pre2's decode in `Sources/MacXTMachine/BusAccess.swift:102–105`, preserving
   existing zero-padding of 64 KiB images and read-only writes. The new regression failed
   on all four boards before the fix. Root boundary tests now validate wrapped reads
   rather than requiring faults at every 128 KiB boundary.

3. Neutralized RTC variable naming and the comparison wording in NOTICE, retaining
   its explicit non-clean-room caveat, copyright and provenance records. No reference
   emulator implementation was copied into the publication.

## Retained behavior and limits

- Kept the interrupt priority mapping, configurable timer priority and RTC line handling.
- A suspected stale DSP interrupt on reset was not reproduced by a reset regression;
  no speculative reset change was made. The added regression covers fresh ordinary/turbo
  board state, not every active-DSP sequence.
- Scheduling architectures differ: current BusTiming.swift:16–116 batches instruction
  time and device deadlines; pre2 EventScheduler.swift:3–46 queues device events.
  No blanket scheduler substitution was attempted.
- This review does not exhaustively compare CPU internals, all device registers, guest
  patches, hot-path optimizations, or every ROM/operating-system combination.

## Publication and validation

Published `AgentiLoop/MacXTMachine` with one root commit,
`107295f2c44a6b1178b8b0fa62c093f9c0a3d1bf`. All 48 published files and filenames passed
case-insensitive scanning for the reference emulator's name. The package preserves
LICENSE, NOTICE.md and PROVENANCE.json. Its six direct dependencies are pinned public
repositories, including M68K; it is not a dependency-free package.

Standalone Release tests: 59 passed. MacXTCore and MacXT Release builds passed with
remote MacXTMachine linkage. Root integration: 500 tests, nine remaining issues in
four KMS/turbo tests, matching the issues recorded before this extraction. Those are
in the already-published Board behavior and were not hidden by changing their tests.
Logs: `/tmp/macxt-machine-review/standalone-tests.log` and
`/tmp/macxt-machine-review/integration-verified.log`.

MacXT's direct local M68K and i860Xp dependencies remain as before; only the machine
package itself is newly remote. This is not a claim that every app dependency is remote.
