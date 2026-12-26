# MacXTChips comparison before extraction

## Scope and method

This is a first comparison and correction checkpoint, not extraction clearance.
The user explicitly requested comparison with Previous and resolution of similarities
using MacXT_pre2 before any package extraction. No package was moved or published.

- MacXT starting revision: `5dcb89ed6748defdb5d756d162fbf6b96926a987`.
- Original-reference checkout: `../MacXT_pre2`, clean at
  `c31a12b85dff24fa62e060590020d7450330c795`.
- Previous: existing local tree `/tmp/prev-cmp/previous-trunk/src`.
  The earlier review identifies that snapshot as SourceForge trunk r1895
  (`~/Documents/MacXT-provenance/review/2026-12-24/REPORT.md:33–34`);
  its revision was not independently established from repository metadata here.
- Three delegated read-only reviews covered Clock/Serial/RAMDAC,
  Floppy/SCSI/Storage, and Ethernet/OpticalECC. Their intermediate transcripts
  were not all retained. Only findings with usable evidence are recorded below;
  this is not a claim of exhaustive line-by-line clearance.

Matching a hardware rule is not by itself evidence of copying. A different rule
in pre2 is not automatically correct for a different chip, and does not erase
historical provenance. Existing independent evidence takes precedence over
changing behavior merely to differ from Previous.

Paths below use `C = Packages/MacXTChips`, `P = /tmp/prev-cmp/previous-trunk/src`,
and `Q = ../MacXT_pre2/Sources/NeXTHardware/Devices`.

## Resolved in this checkpoint

### Empty removable drive: use pre2's medium-not-present response

Before the change, `C/Storage/Sources/SCSITargetKit/Sense.swift:13` used
NOT READY with ASC $04. Previous's empty-drive path sets `SC_NOT_READY`
(`P/scsi.c:434–443`). Pre2 specifically uses key 2 / ASC $3A when media are
absent (`Q/SCSITarget.swift:148–150`). The held SCSI-2 text lists NOT READY /
MEDIUM NOT PRESENT for TEST UNIT READY
(`~/Documents/MacXT-provenance/manuals/scsi2/SCSI2-08.txt:1855–1872`).

MacXT now uses key 2 / ASC $3A. This changes the shared `readyMedia` failure
(`C/Storage/Sources/SCSITargetKit/SCSITarget.swift:165–168`), not command ordering,
reset notification, or media-insertion behavior. Both Storage specifications and
root/package tests were updated:

- `C/Storage/Sources/SCSITargetKit/Sense.swift:13`.
- `C/Storage/Tests/SCSITargetKitTests/DiscoveryRegressionTests.swift:87–101`.
- `Tests/MacXTTests/CDROMDriveTests.swift:18–33,36–55`.
- `C/Storage/CLEANROOM_SPEC.md:110–112,129,184`.
- `C/Storage/CLEANROOM_II.md:141,273,286,290`.

### Findings already different, or not suitable for a pre2 replacement

| Finding | Current evidence | Decision |
| --- | --- | --- |
| REQUEST SENSE allocation 0 | Current target returns no bytes and cites SCSI-2 (`C/Storage/Sources/SCSITargetKit/SCSITarget.swift:172–178`). Pre2 returns four (`Q/SCSITarget.swift:139,167`). | Keep current behavior. Do not restore an older match by copying pre2. `C/Storage/CLEANROOM_II.md:178,274` still needs correction. |
| SCSI geometry | Current image geometry uses 32 KiB/track, four heads and 3600 rpm (`C/Storage/Sources/SCSITargetKit/ModeParameters.swift:12–15,61–71`). The specification records NeXT driver measurements and initialization tests (`C/Storage/CLEANROOM_SPEC.md:295–335`). Pre2 instead supplies 32 sectors and 64 heads (`Q/SCSITarget.swift:190–207`). | Retain the documented current geometry; the old report's bare 32-sector description is not the current 512-byte-sector behavior. Measurements were read, not repeated here. |
| RTC write masks | Current ClockFace stores the entire written byte (`C/Clock/Sources/MC68HC68T1Clock/ClockFace.swift:15–18`), unlike the selective masks flagged in the older review (`REPORT.md:160`). | Do not treat that older finding as current. |
| RTC year after 1999 | The extended tens digit now carries a NeXT kernel citation (`C/Clock/Sources/MC68HC68T1Clock/ClockFace.swift:38–41`). The specification distinguishes pre2's MCCS1850 from this MC68HC68T1 (`C/Clock/CLEANROOM_II.md:67–83`). | Pre2 is not a drop-in clock replacement. Kernel evidence was not independently rerun. |
| Optical check-byte assumptions | The current implementation explicitly derives the ROM diagnostic shape from pre2, but labels the real disk's field/roots/layout unconfirmed (`C/OpticalECC/Sources/OpticalECC/OpticalBlockCode.swift:8–17`). It encodes rows then columns and corrects columns then rows (`:33–60`). | Keep the uncertainty visible. Passing a synthetic diagnostic does not establish real NeXT optical-media compatibility. |

## Remaining work before extraction

The Floppy/SCSI/Storage reviewer returned the following concrete candidate
resolutions. These are **review findings, not implemented or guest-validated fixes**.
Source locations are supplied so the next pass can reproduce the comparison.

| Candidate | Current / Previous | pre2 and required validation |
| --- | --- | --- |
| Media-change unit attention | Insert clears sense without queuing media change (`C/Storage/Sources/SCSITargetKit/SCSITarget.swift:96–103`; `P/scsi.c:1085–1087`). | Pre2 queues $28 (`Q/SCSITarget.swift:100–105,144–147`). Add explicit insertion/reset ordering tests and guest disc-swap validation before adopting; initialization must remain distinct from a later swap. |
| Partial floppy WRITE DATA | Reviewer reports partial sector discarded (`C/Floppy/Sources/Intel82077/Floppy.swift:382,418–431`; `P/floppy.c:1029–1037`). | Pre2 zero-fills and writes before reporting underrun (`Q/FloppyDiskController.swift:465–472`). Check held Intel data sheet and WRITE versus FORMAT semantics; do not change disk writes from the summary alone. |
| Floppy end-of-track result address | Reviewer reports same cylinder/EOT+1 (`C/Floppy/Sources/Intel82077/Floppy.swift:354–356,388–389`; `P/floppy.c:393–402,935–942`). | Pre2 advances cylinder and returns sector 1 (`Q/FloppyDiskController.swift:504,512`). Verify Intel Table 6-6 in the PDF, not scrambled OCR, and distinguish normal completion from overrun. |
| Floppy result-phase interrupt acknowledgment | Reviewer: final result byte clears interrupt (`C/Floppy/Sources/Intel82077/Floppy.swift:189`; `P/floppy.c:820–824`). | Pre2 clears at first result byte (`Q/FloppyDiskController.swift:173`). Still unresolved. |
| Empty-drive MODE SENSE | Current answers without media (`C/Storage/Sources/SCSITargetKit/SCSITarget.swift:145–147`); reviewer reports Previous does too (`P/scsi.c:764–864`). | Pre2's readiness gate rejects it (`Q/SCSITarget.swift:148–150`). Current root test deliberately pins the answer (`Tests/MacXTTests/CDROMDriveTests.swift:30–31`); establish guest requirements before changing it. |
| FORMAT UNIT no-op | Current succeeds on writable media (`C/Storage/Sources/SCSITargetKit/SCSITarget.swift:154`); reviewer cites `P/scsi.c:866–884`. | Pre2 has no FORMAT handler and falls through to invalid-command (`Q/SCSITarget.swift:254–255`). No change yet. |

The Serial/RAMDAC review raised vector-bit replacement and register-edge questions,
but its detailed evidence was not retained in its final result. They are not
clearance findings. The existing vector test uses $81 as the base, leaving the
status field clear (`C/Serial/Tests/Z8530Tests/VectorTests.swift:23–38`); it cannot
alone settle behavior when those base-vector bits are already set.

The Ethernet review raised frame scheduling without padding/check bytes. The
current scheduler passes raw `frame.count`
(`C/Ethernet/Sources/MB8795Ethernet/Ethernet.swift:283–286`) while `WireTime` adds
only preamble/delimiter and gap (`C/Ethernet/Sources/MB8795Ethernet/WireTime.swift:7–9`).
This needs a targeted test and reference check; it was not changed as part of the
empty-media correction.

## Verification and limits

- MacXTChips baseline and post-change package suites completed successfully.
  Swift Testing reported target totals 10, 20, 11, 19, 24, 21, 13 and 6
  (124 reported tests, with seven explicitly skipped optional tests).
- Strengthened empty-drive package regression passed independently.
- First root run found five assertions still expecting ASC $04; those two root
  test locations were updated to $3A. The subsequent root run passed:
  500 reported tests in 14 suites, with 66 explicitly skipped opt-in tests.
- Logs: `/tmp/macxt-chips-comparison-baseline.log`,
  `/tmp/macxt-chips-medium-sense.log`, `/tmp/macxt-chips-empty-drive-test.log`,
  `/tmp/macxt-chips-comparison-root.log`, `/tmp/macxt-chips-comparison-root-fixed.log`.
- No live guest optical-media compatibility test, boot matrix, disc-swap test,
  legal conclusion, or blanket originality claim is made. Pre2's historical
  independence was not audited here.
- Extraction remains blocked. Resolve and test the remaining choices first;
  do not replace this comparison gate with a successful package build.
