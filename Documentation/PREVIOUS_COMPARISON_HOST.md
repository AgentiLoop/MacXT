# MacXTHost pre-extraction checkpoint

## Scope

The next package is MacXTHost. Its manifest declares five library products and no
external package dependencies (`Packages/MacXTHost/Package.swift:12–19`), making it
the dependency-first follow-up to MacXTChips.

This is an in-progress comparison, not publication clearance. No standalone host
repository has been created and no consumer paths have changed in this checkpoint.

- MacXT starting revision: `e260bfd7ebf3630ca270634fe132c462c7e842ed` (clean).
- Author's reference: `../MacXT_pre2`, clean at
  `c31a12b85dff24fa62e060590020d7450330c795`.
- Comparison tree: `/tmp/prev-cmp/previous-trunk/src`; repository revision metadata
  has not been independently verified in this pass.
- Read-only Audio and Media/MediaHost reviews completed with retained citations.
- The Display/GuestScreen review completed, but its persisted final summary lost the
  detailed comparison citations. Its no-code-change conclusion is not accepted as
  clearance; recover or reproduce that evidence before extraction.
- Publication is held for the provenance/specification follow-ups below.

Use hardware/platform evidence and supported pre2 behavior to resolve findings.
Do not change correct behavior merely to differ from another emulator. Passing
host tests does not establish originality, clean-room status or guest compatibility.

## Initial inventory and verification

- 64 tracked package files; the case-insensitive excluded-name scan found no matches
  in their contents. Repeat this check on the actual export and filenames before
  its first commit.
- Four module MIT LICENSE files are present. Preserve their contents byte-for-byte.
- Host baseline `swift test --package-path Packages/MacXTHost` passed: Swift Testing
  reported 3, 22, 17 and 32 tests (74 total), with four explicit optional skips.
  Log: `/tmp/macxthost-extraction-baseline.log`.
- A subsequent host build passed. Log: `/tmp/macxthost-extraction-build.log`.
- No root integration rerun, live guest playback, physical-media access or guest
  boot validation was performed for this checkpoint.

## Documentation issues already identified

The root package README mixes its current overview with older performance reports
and old source/test locations. The performance section is now explicitly labeled
historical (`Packages/MacXTHost/README.md:33–38`); those measurements are not current
implementation validation. No runtime behavior was changed.

The Media extraction record contains historical entries for other modules, including
GuestBrowserHost, Intel82077 and NeXTdimension
(`Packages/MacXTHost/EmulatorMedia/EXTRACTION.json:42–185`). Preserve the record's
historical meaning or scope it explicitly during export; do not represent its hashes
as a manifest of current MacXTHost files.

Existing notices already disclose legacy extraction and non-clean-room status:
`EmulatorAudio/NOTICE.md:3`, `EmulatorMedia/NOTICE.md:3`, and
`EmulatorDisplay/NOTICE.md:3` under `Packages/MacXTHost`. Retain these qualifications.

## Required integration after the comparison gate

Switch these consumers to the external sibling checkout, without an embedded fallback:

- MacXTCore (`Packages/MacXTCore/Package.swift:13`).
- MacXTMachine (`Packages/MacXTMachine/Package.swift:12`).
- MacXTChips (`../MacXTChips/Package.swift:22`).
- MacXTDimension (`../MacXTDimension/Package.swift:17`).
- MacXTBoard (`../MacXTBoard/Package.swift:13,36`), including its availability gate.

The local and public MacXTBoard histories differ, as recorded during chip extraction;
do not force-push or overwrite either implementation. Verify the actual branch state
before publishing its dependency-only update.

## Reusable workflow

Saved skill: `extract-macxt-package` ("Extract next MacXT Swift package"). It covers
comparison, supported fixes, tracked-file export, excluded-name checks, license and
provenance preservation, standalone testing/publication, external-only consumer
linkage, integration verification, and honest checkpoint reporting.

## Retained review findings and publication gate

The following are delegated review findings, not independently verified conclusions
by the coordinator. Full retained summaries are `.agent/subagents/0032D13D.md`
(Audio) and `.agent/subagents/62CA96AA.md` (Media). Do not infer copying or legal
clearance from matching arithmetic, platform APIs or file-format constants.

### Audio

- The reviewer found different playback queues: current `EmulatorAudio/Sources/EmulatorAudio/SampleRing.swift:32–41`
  and `SoundBuffer.swift:9,24,57`, versus `Previous/src/gui-sdl/sdlaudio.c:51–76`
  and `snd.c:468–475`; pre2 uses an array/read position and a different cap
  (`../MacXT_pre2/Sources/MacXT2/HostAudio.swift:14–22,54–81`). Here `Previous/src`
  abbreviates the local comparison source tree named above.
- The mu-law expression matches pre2's expression closely:
  `EmulatorAudio/Sources/EmulatorAudio/SoundSource.swift:23–27` versus
  `../MacXT_pre2/Sources/NeXTHardware/Devices/SoundInterface.swift:193–199`.
  The reviewer says `EmulatorAudio/PROVENANCE.json:26–30` does not record this
  observation adequately. Establish and document the origin without inventing
  copying or independence; do not rewrite correct arithmetic merely to differ.
- ATC's provenance needs clarification: `EmulatorAudio/PROVENANCE.json:14–18`
  labels adapted legacy source, while `Sources/EmulatorAudio/ATCFrameCounts.swift:1`
  cites the specification. The layout evidence cited by
  `EmulatorAudio/CLEANROOM_SPEC.md:10–13` was not inspected by the reviewer.
- Historical hashes and old filenames in Audio's two JSON records are not a
  current-source inventory. Preserve historical records, explicitly label them,
  and document current coverage without claiming newly calculated hashes prove origin.
- Reviewer recommendation: no runtime rewrite justified by the comparison, but
  resolve the origin/documentation items before publishing. No real audio-device
  validation was performed.

### Media

- Reviewer found shared host APIs rather than an unsupported emulation rule:
  `EmulatorMedia/Sources/EmulatorMedia/FileStore.swift:60–93` versus
  local `file.c:384–406,743–775`, `scsi.c:1100–1107`, and `floppy.c:1153–1160`.
  Pre2 read-only fallback is at `Devices/SCSITarget.swift:74` and
  `Devices/FloppyDiskImage.swift:25–26` under `../MacXT_pre2/Sources/NeXTHardware`.
- Reviewer located independent disk-label definitions for the matching offsets:
  `EmulatorMedia/Sources/EmulatorMedia/DiskImageTools.swift:43–81`, and
  pre2's `Reference/NeXTSTEP33Developer/Headers/bsd/dev/disk_label.h:23–47`
  plus `bsd/sys/disktab.h:31–75`. No runtime replacement is justified from this alone.
- Metadata coverage and current API documentation need reconciliation. Reviewer
  cites omitted HFSVolume/HostDisc coverage, `Media.swift:40` activity, and
  `AppleCDLayout.swift:12` blockAlignedAppleMap. Old extraction hashes must remain
  labeled historical, not silently replaced with claims about origin.
- Further behavior candidates, not fixes yet: opening non-regular files before
  type validation (`FileStore.swift:60–82`), and 16 versus 24 bytes for the boot
  filename (`DiskImageTools.swift:47,65` versus pre2's `bsd/sys/disktab.h:36,70`).
  Reproduce and validate before making changes.

All current module paths in these lists are relative to `Packages/MacXTHost`.

### Directly verified corrections shipped

- `913ad25`: mark older performance reports as historical rather than current tests.
- `7c1a3a4`: GuestScreen notice now distinguishes the moved declaration from added
  sizes (`GuestScreen/NOTICE.md:3`, `Sources/GuestScreen/ScreenSize.swift:13–18`).
  The coordinator compared the original file at MacXT `5aa9527` directly.
- `d72fcbe`: correct the no-fsync claim in the media specification. Current
  `EmulatorMedia/Sources/EmulatorMedia/FileStore.swift:15–18,72` attempts fsync on
  release of a writable regular-file descriptor; it does not report the result.
  `EmulatorMedia/CLEANROOM_II.md:177–180` now describes that limitation.

Builds passed after each documentation correction. No production behavior was
changed. Next: resolve the retained provenance/specification questions, recover
display comparison evidence, then reassess the extraction gate. Do not publish
from this partial comparison checkpoint.
