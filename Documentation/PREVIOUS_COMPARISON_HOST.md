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
- Read-only reviews are running for Audio, Display/GuestScreen, and Media/MediaHost.
  Their conclusions must be retained with exact source citations before deciding
  whether any unsupported similarities require changes.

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
