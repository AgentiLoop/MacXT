# Measured SCSI adoption from MacXT2

## Changes retained

MacXTChips commits `184e4ed` and `5e6776d` implement:

- Later disc insertion queues unit attention 6/0x28. Initial media remains immediately
  usable; an already pending reset retains priority. INQUIRY and REQUEST SENSE do
  not consume the pending disc-change announcement. Ejection clears stale change
  attention. Implementation: `../MacXTChips/Storage/Sources/SCSITargetKit/SCSITarget.swift:75–116,144–155,191–207`.
- A fully validated TEST UNIT READY fast path avoids packing command fields while
  preserving malformed-command fallback, sense retention, and reset notification
  (`SCSITarget.swift:121–143`).
- The existing MacXT INQUIRY payload is retained, with a validated common-case
  dispatch path (`SCSITarget.swift:122–125`). MacXT2's slower INQUIRY was not adopted.
- An immutable full no-error REQUEST SENSE response avoids repeated allocation;
  shorter allocations and actual errors retain the existing response construction
  (`SCSITarget.swift:191–207`). This is a local optimization, not copied MacXT2 code.

The Previous match and MacXT2 difference for media insertion are recorded in
`PREVIOUS_COMPARISON_CHIPS.md:69`. MacXT2's queue and command gate were inspected
at `../MacXT_pre2/Sources/NeXTHardware/Devices/SCSITarget.swift:100–117,144–167`.
Unlike the reference's unconditional replacement of pending attention, the retained
implementation preserves MacXT's existing pending-reset priority contract.

Root `Package.swift:16` now explicitly selects the sibling `../MacXTChips` package.
SwiftPM workspace state confirmed that filesystem dependency is the one used by
MacXT. Other remote dependencies are unchanged. This is local integration, not a
published remote pin update; a fresh checkout needs that sibling at `5e6776d`.

## Benchmark method and results

Baseline: byte-for-byte source copies of the five SCSITargetKit files from Chips
`fbeb829`, compiled as a separate library target. Candidate: the sibling Chips
library. Both use the same Release executable, equivalent library boundaries,
identical command arrays, and file-backed synthetic 4096-byte media. No user image
was accessed. The executable creates and removes its own temporary image.

Each final run used 100,000 warm-up iterations, 15 alternating-order rounds of
500,000 iterations per workload. Three final runs yielded 45 samples per side.
The table pools those samples and reports median ns/workload (lower is better).

| Workload | Baseline | Retained candidate | Time change |
| --- | ---: | ---: | ---: |
| TEST UNIT READY | 13.141 | 3.536 | -73.09% |
| INQUIRY | 143.497 | 133.195 | -7.18% |
| Read 2,048 bytes | 397.534 | 396.112 | -0.36% |
| Empty MODE SENSE + REQUEST SENSE | 143.302 | 98.360 | -31.36% |
| Reset + ready/sense/ready | 102.063 | 74.372 | -27.13% |
| Eject/reinsert + ready/sense/ready | 107.172 | 86.991 | -18.83% |

Each of the three final runs also had a lower candidate median for every listed
workload. The sub-percent read result is effectively unchanged, not evidence of a
meaningful read-path improvement. Disc-swap behavior deliberately differs: the
candidate additionally reports changed-media attention. Empty MODE SENSE behavior
was NOT changed to MacXT2's rejection policy; its improvement is in REQUEST SENSE.

Earlier candidates showed INQUIRY or empty-mode-sequence regressions and were not
accepted as final. Final native-INQUIRY dispatch and no-error sense optimization
removed those measured median regressions. This establishes no measured median
slowdown in these workloads, not a universal guarantee or whole-emulator speedup.
No booted-guest disc-swap test or display/floppy benchmark was performed.

Harness and raw logs remain at `/tmp/macxt-scsi-adoption/`:
`Package.swift`, `Sources/Benchmark/main.swift`, `Sources/BaselineSCSI/*.swift`,
`accepted-1.log`, `accepted-2.log`, `accepted-3.log`. The checksum keeps command
results observable. Command: `swift run --package-path /tmp/macxt-scsi-adoption -c release Benchmark`.

## Verification

- MacXTChips Release suites: 125 reported tests across eight test targets passed,
  including optional tests reported as skipped. Log: `accepted-tests.log`.
- New/updated package regressions cover initial media, later swap, repeated ready,
  inquiry, direct/zero-length sense, absent LUN, reset ordering, eject-before-attention,
  data-command gating, malformed readiness commands and retained sense:
  `../MacXTChips/Storage/Tests/SCSITargetKitTests/DiscoveryRegressionTests.swift:87–146`.
- MacXT Release build passed: `accepted-root-build.log`.
- Four focused storage integration tests passed: `accepted-root-tests.log`.
  Root replacement-disc test now consumes and checks 6/0x28 before ejecting:
  `Tests/MacXTTests/CDROMDriveTests.swift:47–54`.
- Full MacXT suite: 500 reported tests, nine issues in KMS/turbo tests, no storage
  failures. This matches the previously recorded nine-issue pattern; the full
  suite is NOT green. Log: `accepted-full-root-tests.log`.

No floppy, palette, Caps Lock, FORMAT UNIT, geometry, or zero-allocation sense
policy changes were made. No claim of independent origin or removal of every
Previous match is made. Nothing was pushed or published.
