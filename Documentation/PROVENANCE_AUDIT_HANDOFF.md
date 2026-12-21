# Provenance audit findings and independent-verification handoff

## Purpose and status

This document records the completed MacXT/Previous resemblance audit reported in the accompanying conversation. The original audit was documentation-only: no implementation corrections were made then. The comparison and scans have not been rerun. The appended independent follow-up records the subsequent MacXT changes and their verification; it does not revise the historical comparison results.

The intended next task should investigate MacXT's evidence gaps without opening Previous's source or using its implementation as a specification. No Previous source excerpts or replacement algorithms are included here. This document was prepared from a source-comparison audit; it is **not an independently derived clean-room specification** or a certification of independent origin.

Resemblance does not establish copying. Conversely, negative text and identifier scans do not establish independent origin. Findings below are unresolved questions, not instructions to change working behavior merely to make it different.

## Audit snapshot and scope

| Item | Recorded scope |
|---|---|
| MacXT revision | `59c6ded3a550d6f114f6c191773282c0b0f1058c` |
| M68K revision | `e7c806b4934341cd1ba2317aff0fbc73f08ea131` |
| I860 revision | `eb2bc43e294708e6a061c45f719011ea0f90f07f` |
| DSP revision | `8cd3bc1839b4b122ec3eaec66c55e1047672c4e0` |
| Comparison snapshot | Previous SVN revision 1870, fresh export |
| Automated coverage | 282 MacXT source files; 71 dependency source files: M68K 26, I860 33, DSP 12; compared against 376 Previous source files |
| Detailed review | Selective behavioral inspection, not exhaustive semantic review |

All line references below refer to the audited snapshot, not a promise about future line numbering. Scan totals and comparison observations are retained from the completed audit; they are not fresh verification results from writing this handoff.

## Findings chart

The behavior described here is the audited **MacXT behavior**, not a required target for a replacement.

| ID | Area and finding | Assessment | Independent follow-up |
|---|---|---|---|
| F1 | Sound underrun retry uses 100 µs; the audit reported the same delay in the comparison implementation. The MacXT specification labels it `[MacXT]`. | Unresolved rationale for a matching scheduling choice. | Establish whether hardware or guest behavior constrains the delay. Otherwise document and test it as an explicit emulator scheduling policy. |
| F2 | OpticalECC uses field polynomial `0x11D`, coefficients `0F 36 78 40`, a 32×32-to-36×36 arrangement, column-first encoding and row-first decoding. The audit reported matching choices but different decoder implementations. | MacXT's specification explicitly leaves polynomial, roots, byte placement and codeword order assumed; passing the described ROM test does not settle those assumptions. | Seek independently sourced format documentation or real-drive data with known provenance. Separate ROM-test compatibility from real-media compatibility. |
| F3 | TMC clears `0x04` in the third control-register byte. The audit reported matching masking behavior. | The inspected specification states the rule without establishing its derivation. | Establish the register field and write behavior from independent documentation or hardware observation; retain an explicit assumption if unavailable. |
| F4 | A TMC video-register write clears the stored pending bit, but only a write with bit 0 set releases the interrupt line. The audit reported matching behavior. | The MacXT specification labels the write-with-bit-0-clear behavior `[compat]`. | Independently determine pending-bit and IRQ semantics, including writes with bit 0 clear while an IRQ is asserted. |
| F5 | Sound attenuation uses 2 dB per step and silence at count 43. The audit reported matching choices. | Weaker resemblance: MacXT documents a rationale but calls even spacing assumed. | Verify the attenuation curve and mute boundary from device documentation or measurements; distinguish measured facts from interpolation. |
| F6 | MacXT's sound filter derives coefficients from 50/15 µs constants; the inspected comparison used different fixed coefficients and calculation. | Difference, not a literal coefficient reproduction. MacXT's time constants remain documented assumptions. | Independently support the time constants and validate the intended response; no rewrite is justified by this comparison alone. |
| F7 | MacXT's provenance record says some names were previously taken and renamed, and that specifications initially described existing code. | Historical statements in project documentation, not independently reconstructed history. Specification titles and renaming do not prove independent origin. | Preserve the historical qualifications and attach traceable independent evidence to any future derivation claims. |

### MacXT evidence locations

Paths are relative to the repository root. These are the evidence locations recorded by the audit.

| Findings | Source | Specification or provenance record |
|---|---|---|
| F1 | `Packages/MacXTBoard/NeXTKMS/Sources/NeXTKMS/KMS.swift:277–291` | `Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md:181–185` |
| F2 | `Packages/MacXTChips/OpticalECC/Sources/OpticalECC/ReedSolomon.swift:6–36,67–105,108–136` | `Packages/MacXTChips/OpticalECC/CLEANROOM_SPEC.md:75–108` |
| F3 | `Packages/MacXTBoard/NeXTTurboMemoryController/Sources/NeXTTurboMemoryController/TMC.swift:46–52` | `Packages/MacXTBoard/NeXTTurboMemoryController/CLEANROOM_SPEC.md:137` |
| F4 | `Packages/MacXTBoard/NeXTTurboMemoryController/Sources/NeXTTurboMemoryController/TMC.swift:56–58` | `Packages/MacXTBoard/NeXTTurboMemoryController/CLEANROOM_SPEC.md:140` |
| F5 | `Packages/MacXTBoard/NeXTKMS/Sources/NeXTKMS/KMS.swift:316–323` | `Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md:204–213` |
| F6 | `Packages/MacXTBoard/NeXTKMS/Sources/NeXTKMS/KMS.swift:332–347` | `Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md:215–220` |
| F7 | `Documentation/PROVENANCE.md:9–16,26–35` | Remaining assumptions and coverage qualifications: `Documentation/PROVENANCE.md:78–82,270–290` |

## Negative scan results and their limits

| Check | Reported result | What it does not establish |
|---|---|---|
| Whole-source-file byte hashes | No identical source files in the scanned MacXT and CPU dependency sets. | Does not exclude partial copying, translation or rewriting. |
| Eight-word comment sequences | No shared sequences in the scanned MacXT and CPU dependency sets. | Does not exclude shorter or paraphrased material. |
| Quoted strings longer than 20 characters | No identical strings in the MacXT scan. | This result does not claim equivalent string coverage for the CPU dependencies. |
| Targeted distinctive identifiers | No hits for the audit's targeted identifier list across the scanned sets. | Not an exhaustive audit of expressive naming or semantic structure. The comparison-specific names are intentionally omitted from this implementation handoff. |
| Other long identifier overlaps | The audit characterized observed overlaps as generic or API names. | Not a blanket clearance of every name or implementation. |

These results concern the recorded snapshots only. The audit's initial scan against an empty comparison directory was discarded; the reported results came from the fresh revision-1870 export. No usable subagent reports contributed to the completed audit. No builds or tests were run for that read-only audit.

## Instructions for an independent follow-up task

1. Do not open Previous source, comparison extracts or comparison-derived implementation notes. This handoff identifies questions; it does not supply authoritative answers.
2. For each finding, distinguish hardware facts, observable guest requirements, mathematical consequences of independently established parameters, and emulator policy choices.
3. Prefer first-party hardware manuals, original vendor documentation, independently examined guest code, or reproducible real-hardware/media observations. Record exact source locations and provenance. Assess any other source's independence before relying on it.
4. A successful boot or self-test establishes only what that test observes. Tests that repeat existing MacXT constants do not independently justify those constants.
5. Do not rename variables, alter constants or rewrite algorithms merely to reduce similarity. If independent evidence confirms existing behavior, retain it and document the evidence. If evidence contradicts it, make a narrowly scoped correction with tests.
6. If evidence is unavailable, leave the finding explicitly unresolved. Do not promote an assumption to a hardware fact or claim real-media compatibility from a ROM round trip alone.

### Acceptance criteria per finding

- Record the finding ID and the current MacXT revision reviewed.
- Cite independent evidence precisely, including its limitations and how it supports the decision.
- State the disposition: confirmed behavior, corrected behavior, explicit emulator policy, or unresolved assumption.
- For any implementation change, add or update focused tests whose expected results have a documented basis; run the relevant tests and guest regression checks and record actual results.
- Update the affected specification/provenance text without erasing the historical record.
- Do not claim that resolving these findings certifies the entire repository's provenance. Detailed semantic review and processor-core provenance remain outside the conclusions of the recorded automated scans.

## Independent follow-up — December 20, 2026 (local EST)

Starting MacXT revision: `59c6ded3a550d6f114f6c191773282c0b0f1058c`.
Previous source was not opened, fetched, searched, or compared in this follow-up. The handoff
and the KMS, TMC, OpticalECC and provenance Markdown records were the evidence inputs;
MacXT's KMS implementation, tests and board manifest were read to implement and verify the
change. No new manufacturer manual, guest disassembly, real hardware or real-media capture
was examined. Existing documents' accounts of earlier measurements are not new measurements.

### Dispositions

| ID | Disposition and action | Evidence and limits |
|---|---|---|
| F1 | **Explicit emulator policy; implementation changed.** Replace the unexplained 100 µs fallback with the smallest whole-microsecond interval spanning one 44.1 kHz output frame: 23 µs. Use it after empty DMA and while the line is off. | `Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md:175–192` cites NeXT's `sound/soundstruct.h` for the output rate and now separately labels the retry choice. The rate does not prove the retry timing; the policy deliberately limits refill polling to about one attempt per output frame. Normal buffer durations and their fractional remainder are unchanged (`Sources/NeXTKMS/KMS.swift:277–293`). More empty-DMA polling than before is an accepted policy cost, not a measured performance improvement. Guest-boot validation remains pending. |
| F2 | **Unresolved assumption; implementation unchanged.** | `Packages/MacXTChips/OpticalECC/CLEANROOM_SPEC.md:75–108` separates the ROM round-trip observations from unknown field/format parameters. No independent drive-format source or captured codeword was obtained. Substituting another polynomial or layout solely to differ would not establish authenticity. Real-media compatibility is not established. |
| F3 | **Unresolved assumption; documentation corrected.** Retain the mask, remove the unqualified hardware explanation. | `Packages/MacXTBoard/NeXTTurboMemoryController/CLEANROOM_SPEC.md:133–149` now explicitly identifies the old "no parity memory" label as unsupported. Section 3.2's register/boot observations do not establish byte 18 bit 2's write semantics. |
| F4 | **Unresolved assumption; documentation clarified.** Retain the split pending/IRQ behavior. | Same TMC specification, section 3.6: bit-0-clear writes remain an unresolved hardware question. Neither a plausible alternative latch model nor a test that reproduces current behavior supplies independent evidence. |
| F5 | **Unresolved assumption; documentation clarified.** No arbitrary attenuation change. | `Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md:211–222` distinguishes the documented level/range endpoints from both assumed equal spacing and assumed silence at count 43+. Passing gain tests validates the chosen model only. |
| F6 | **Unresolved time constants; implementation unchanged.** | KMS specification, section 3.6, retains the 50/15 µs assumption. The existing step/high-frequency test passed, but it checks the assumed model rather than NeXT hardware. The handoff does not justify a resemblance-driven filter rewrite. |
| F7 | **Historical qualifications preserved.** | `Documentation/PROVENANCE.md:9–16,26–35` was not altered. No names, notices, attribution or historical admissions were removed. This work is not a clean-room certification or an assertion that all resemblance has been eliminated. |

### Changed files and commits

- `b75a573`: `Packages/MacXTBoard/NeXTKMS/Sources/NeXTKMS/KMS.swift` — only the fallback retry scheduling and its policy comment.
- `160a1d7`: `Packages/MacXTBoard/NeXTKMS/Tests/NeXTKMSTests/KMSTests.swift:245–299` — update the old delay expectation; add a three-mode boundary/recovery test. It verifies the rounding inequality, no early request, repeated underrun, IRQ acknowledgement, disabled-line suppression, re-enable, resumed sample output and normal timing, and stopping.
- `76e1d36`: `Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md` — rationale for F1 and explicit mute-boundary uncertainty for F5.
- `c183669`: `Packages/MacXTBoard/NeXTTurboMemoryController/CLEANROOM_SPEC.md` — F3/F4 evidence qualifications, no TMC implementation change.
- This handoff: preserve the original snapshot and append the change record and remaining gaps.

### Verification actually performed

Commands ran from the MacXT checkout; paths below are relative to that checkout.

| Command | Actual result | Local log |
|---|---|---|
| `swift test --package-path Packages/MacXTBoard --filter NeXTKMSTests` before edits | 19 tests passed; opt-in benchmarks not exercised | `/tmp/macxt-provenance-kms-baseline.log` |
| `swift build --package-path Packages/MacXTBoard --target NeXTKMS` after repair | Build passed | `/tmp/macxt-provenance-kms-build-fixed.log` |
| `swift test --package-path Packages/MacXTBoard --filter NeXTKMSTests` after edits | 20 tests passed, including three retry-mode cases; reported sample checksum vector identical to baseline | `/tmp/macxt-provenance-kms-tests.log` |
| `swift test --package-path .` | Runner reported 386 tests passed; opt-in boot/media/benchmark cases skipped | `/tmp/macxt-provenance-root-tests.log` |
| `swift test --package-path Packages/MacXTBoard` | Exit 0; all 13 target-run summaries passed (6, 5, 6, 6, 3, 5, 20, 5, 6, 13, 12, 2, 5 tests); four opt-in benchmarks skipped | `/tmp/macxt-provenance-board-tests.log` |

An initial edit-tool application landed on the wrong countdown assignment and malformed the
divisor. The first Swift build rejected it; the start countdown was restored to 1 and the
intended fallback changed before the successful build or any commit. The Xcode build tool
also rejected the package-path invocation; verification used SwiftPM instead. No failed
build is represented as passing.

**Not performed:** ROM sound self-tests, NeXTSTEP/OPENSTEP Workspace boots with this change,
real-drive tests, new manufacturer-manual research, comparison scans, or processor-core
provenance review. The root suite explicitly skipped `boardBootMatrix`, `bootModeRealBoot`,
`nvramROMBootDiagnostic` and other opt-in guest tests. Unit/integration passes do not close
that guest-regression gap. Temporary logs are local execution records, not archived fixtures.

**Overall status:** F1 has a documented, tested replacement scheduling policy, pending guest
regression validation. F2–F6 remain hardware-evidence gaps; F7's historical record is preserved.
This bounded pass does not establish repository-wide originality.

## F1 guest-boot regression — December 20, 2026, 20:59 EST

Tested revision: `7c34091`, clean worktree before execution. This cycle changes no
implementation or test expectations. It closes the previously unexecuted **Workspace
boot matrix** portion of F1, not the ROM sound-test or playback-validation portions.
Previous source and comparison harnesses were not opened or run.

### Method and acceptance criteria

Used the existing `boardBootMatrix` in `Tests/MacXTTests/ZZDiskBootTests.swift:32–54`:
each board receives a separate temporary copy of the supplied installed disk, deleted
after the case. The original disk is never passed to the writable boot target. The
checker (`:77–198`) requires File Viewer to be recognized within the limit, records
execution failures/stops, and checks clock-chip elapsed seconds against device time
every 20 seconds. These are boot/clock checks, not assertions about audible output.

Both commands ran at the repository root, with `swift test -c release --filter
boardBootMatrix`, and the following environment (absolute paths were passed):

| Variable | Value |
|---|---|
| `MACXT_BOOT_ROM` | `roms/68040/Rev_2.5_v66.BIN` |
| `MACXT_BOOT_TURBO_ROM` | `roms/68040 (turbo)/Rev_3.3_v74.BIN` |
| `MACXT_BOOT_SECONDS` | `240` |
| `MACXT_BOOT_MATRIX_HD` | `boot/nextstep33-hd.img`, then `boot/openstep42-hd.img` |
| `MACXT_BOOT_OUT` | `/tmp/macxt-provenance-f1-nextstep`, then `/tmp/macxt-provenance-f1-openstep` |

### Observed results

Both release builds and both test commands exited successfully. NeXTSTEP: one
parameterized test with four cases passed in 43.677 host seconds. OPENSTEP: one
parameterized test with four cases passed in 81.064 host seconds. All eight cases ran
240 device seconds; no clock assertion failed. First File Viewer recognition:

| Board | NeXTSTEP 3.3 device seconds | OPENSTEP 4.2 device seconds |
|---|---:|---:|
| NeXTcube | 60 | 140 |
| NeXTstation Color | 80 | 160 |
| NeXTcube Turbo | 60 | 120 |
| NeXTstation Turbo Color | 80 | 140 |

Local logs (not committed fixtures) and SHA-256:

- `/tmp/macxt-provenance-f1-nextstep.log`: `b44604fb31ab05f7cab8fde3dd83159a705594af02b21a611f38dcbe782c5039`
- `/tmp/macxt-provenance-f1-openstep.log`: `73b4f6a90e2f77c13ecc05eabbd5df7d481e19ea6e36c00027c8cdc5487e0def`

Input SHA-256 values recorded after the runs:

- v66 ROM: `1b753890b67095b73e104c939ddf62eca9e7d0aedde5108e3893b0ed9d8000a4`
- v74 ROM: `d6d1bb6ec22eb7e8b5ce847012e46d026fea8088bade3a997f59076b86ae4ba2`
- NeXTSTEP disk: `240b4160ad32df4e887f20ffa1135cedb60d8136be4cc28870e860749041dc5c`
- OPENSTEP disk: `945491f88a8fadd726a3e0cb582a359e875ad80a6ba25b535aa1261d0018c5a8`

### Remaining limits and next work

F1 remains an explicit emulator policy: these runs establish Workspace boot regression
coverage on four boards with these two images, not hardware underrun timing, acoustic
fidelity, or exercised sound-IRQ recovery. ROM sound self-tests and dedicated guest
playback checks remain pending. F2–F6 still need independent hardware/format evidence;
F7's historical qualifications remain intact. No new manufacturer research was performed.
The overall originality goal is **not** established.

No parity destinations were supplied or found in the checked `.agent` JSON or this
tab's progress file. Assumed none configured; unrelated worktrees were not modified.

## F1 ROM sound diagnostic regression — December 20, 2026, 21:07 EST

Starting revision: `554a71b`. Test committed as `659be24`,
`Tests/MacXTTests/ROMSoundTests.swift:1–63`. No emulator implementation changed.
No Previous source, comparison extracts or legacy comparison harnesses were opened or run.
No new manufacturer research was performed. The flag's evidence is the existing
`Packages/MacXTChips/Clock/CLEANROOM_SPEC.md:272–285`, documenting the ROM's own
configuration prompt: NVRAM byte 14 bit 6 selects sound-out tests. This is a regression
check against the vendor ROMs, not a new derivation of hardware timing.

### Reproducible method

Run at the repository root (the ROMs are external assets, not added by this change):

```sh
MACXT_SOUND_ROM="$PWD/roms/68040/Rev_2.5_v66.BIN" \
MACXT_SOUND_TURBO_ROM="$PWD/roms/68040 (turbo)/Rev_3.3_v74.BIN" \
swift test -c release --filter romSoundDiagnostics
```

The test runs all four boards, each twice on a fresh machine, with no disks and an
empty boot command. It uses NVRAM byte 14 = `09` for the control and `49` for sound
self-tests, recomputes the NVRAM checksum, and captures the existing `SoundBuffer`
output every 10 ms over 40 device seconds. It requires that the processor does not
stop; screen recognition must contain `test passed`, must not contain `failed`, and
must include `Sound Out` exactly when the flag is enabled. Enabled runs must deliver
nonzero samples; control runs must deliver no samples. Counts below are individual
Int16 channel samples, not stereo frames. Exact counts are observations, not test
oracles copied from another emulator.

### Results and test repair

The first build succeeded, but the native-size OCR assertions failed in all eight
runs: text was split into `System` and `test passed`, and small bitmap glyphs were
misrecognized (`p88seo`, `p8sseo`, `passec`). Audio assertions did not fail. This was
not represented as a passing test. The test now magnifies the framebuffer threefold
before accurate OCR, requires the intact phrase `test passed`, checks absence of
`failed`, and additionally checks `Sound Out` against the flag. It does not accept
misspelled variants as success.

The repaired release build passed; all four parameterized cases (eight ROM runs)
passed in 35.501 host seconds. Every run reported `test passed`; only enabled runs
listed `Sound Out` and produced samples:

| Board | Control samples | Enabled samples | Enabled nonzero samples |
|---|---:|---:|---:|
| NeXTcube | 0 | 23168 | 6768 |
| NeXTstation Color | 0 | 23168 | 6768 |
| NeXTcube Turbo | 0 | 8192 | 4084 |
| NeXTstation Turbo Color | 0 | 8192 | 4084 |

Local logs and SHA-256 (not committed fixtures):

- Initial failing OCR run: `/tmp/macxt-provenance-f1-romsound.log`, `f6cdab7cc2a1a3831427f5b9de43dee33808681ad365438f130e7d32a26442ad`.
- Passing repaired run: `/tmp/macxt-provenance-f1-romsound-scaled.log`, `471b75f1dc5c80ee9960b205e5470570426067d750804817c9c499c9e0faf5fd`.

### Disposition and remaining work

F1's ROM sound self-test regression is now exercised with both ROM revisions and
all four boards; its Workspace regression was completed in the preceding section.
Dedicated NeXTSTEP/OPENSTEP playback validation remains pending. Nonzero captured
samples and a ROM pass do not prove acoustic fidelity, all IRQ-recovery paths, or
hardware underrun timing. The 23 µs retry remains explicit emulator policy.
F2–F6 still require independent hardware/format evidence; F7's historical
qualifications remain preserved. Repository-wide originality is not established.
No parity destinations were supplied; the preceding configuration check found none.
Assumed none configured; unrelated worktrees were left untouched.

## F1 guest alert-playback regression — December 20, 2026, 21:14 EST

Starting revision: `9e61d6c`. New test committed as `8221db7`:
`Tests/MacXTTests/GuestAlertPlaybackTests.swift:1–59`. No emulator implementation
changed. Previous source, comparison extracts and legacy comparison harnesses were
not opened or run. No manufacturer manual was consulted in this cycle.

### Basis and acceptance criteria

`Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md:234–256` records prior guest
Command-key alert observations. That supplied a test hypothesis, not a waveform
oracle. This cycle independently exercised key code `2D` with left Command (`08`)
in the supplied installed guests and observed the resulting captured audio.
The test uses current MacXT interfaces and the existing `guestScreenText` helper;
it does not reuse an old comparison harness or its expected checksums.

Each board boots a separate disposable copy of the installed image for 240 device
seconds; only that copy is opened writable and it is deleted afterward. The test
requires File Viewer on screen and a two-second idle control with zero samples.
It then sends the key down for 80 ms and releases it, captures another two seconds,
and requires nonzero samples. Another two-second interval must contain no samples.
This alert/quiet sequence runs twice to exercise playback restarting after silence.
The audio buffer is drained every 10 ms throughout boot and measurement, so boot
sound cannot remain queued to satisfy an alert assertion. Each execution slice
requires the CPU not to be stopped. No network attachment is installed.

### Reproduction and observed results

At the repository root, run the following once for each disk (`nextstep33-hd.img`
and `openstep42-hd.img`):

```sh
MACXT_PLAYBACK_HD="$PWD/boot/nextstep33-hd.img" \
MACXT_SOUND_ROM="$PWD/roms/68040/Rev_2.5_v66.BIN" \
MACXT_SOUND_TURBO_ROM="$PWD/roms/68040 (turbo)/Rev_3.3_v74.BIN" \
swift test -c release --filter guestAlertPlayback
```

Both release builds passed on the first attempt. Both parameterized runs passed
all four boards (NeXTcube, NeXTstation Color, NeXTcube Turbo, NeXTstation Turbo
Color): eight guest boots, sixteen alert probes. NeXTSTEP completed in 40.773 host
seconds; OPENSTEP in 78.064. Every idle control and every post-alert quiet interval
contained zero samples. Every alert produced nonzero samples:

| Guest | Samples per alert, on every board and both attempts | Nonzero samples per alert |
|---|---:|---:|
| NeXTSTEP 3.3 | 6784 | 6768 |
| OPENSTEP 4.2 | 23296 | 23140 |

Counts are individual Int16 channel samples, not frames. They are observations,
not hard-coded test expectations or independently measured hardware waveforms.

Local logs and SHA-256 (not committed fixtures):

- `/tmp/macxt-provenance-f1-playback-nextstep.log`: `4038a0b9b75a2315f567efe7364438474b4700d181edfb24e2aeb0e6a5024a8c`.
- `/tmp/macxt-provenance-f1-playback-openstep.log`: `4e1cf42af55c2d73109d5d652ddea230b0ebc8ef6de454612cbff9feed0f5394`.

Post-run hashes of both original disk images and both ROMs exactly matched the
input hashes recorded at lines 188–191 above. The source disks were not booted
writable. No rerun of the earlier standalone boot or ROM diagnostic matrices was
needed: these new boots specifically exercised guest-triggered audio.

### Disposition and remaining limits

F1 now has the previously requested Workspace, ROM diagnostic and dedicated guest
playback regression coverage, with the latter limited to system alerts and restart
after silence. Its disposition remains **explicit emulator policy**, not a measured
hardware retry interval or proof of independent historical origin. These tests do
not establish waveform fidelity, full media/codec playback, all underrun/IRQ paths,
or long-duration streaming stability. No hardware-equivalence claim is made.

F2–F6 remain unresolved independent hardware/format-evidence questions. F7's
historical qualifications are unchanged. Repository-wide originality is not
established. Next valuable work is first-party hardware/format documentation for
those assumptions, not another run of these unchanged regression matrices.

No parity folders were supplied in this cycle; the existing progress record says
none were configured. Assumed none; unrelated worktrees were not modified.

## F5/F6 first-party sound documentation — December 20, 2026, 21:19 EST

Starting revision: `5a0ed42`. Specification update: `a2f9248`,
`Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md:220–228`. This cycle narrows F5's
uncertainty using a vendor manual; no emulator behavior changed. No Previous
source or legacy comparison harness was opened or run.

### Sources and reproduction

Downloaded NeXT's *Sound, Music, and Signal Processing: Reference* from the
Bitsavers `Release_1_Dec90` archive using curl; extracted text with
`mutool draw -q -F txt`. Bitsavers hosts the scan of NeXT's documentation.
Page references below are one-based PDF pages, with printed labels separately.

Reference source URL:
`https://www.bitsavers.org/pdf/next/Release_1_Dec90/Sound_Music_and_Signal_Processing_Reference_Dec90.pdf`

Local PDF: `/tmp/macxt-next-sound-reference-dec90.pdf`, 22,950,979 bytes.
SHA-256: `c5499ac971cb8e772b552e84d0a04f76dcb39e2333ef7dcb826ef68466d7f875`.
Text: `/tmp/macxt-next-sound-reference-dec90.txt`.

The companion *Concepts* scan was also downloaded and searched. Its matches
concerned sound formats and general audio concepts, not the disputed parameters.
Source URL:
`https://www.bitsavers.org/pdf/next/Release_1_Dec90/Sound_Music_and_Signal_Processing_Concepts_Dec90.pdf`

Local PDF: `/tmp/macxt-next-sound-dec90.pdf`, 10,978,405 bytes.
SHA-256: `b11ccc089a7d5d6e4748b3711ae19ea1e5d43f73f97e2d6856b2b1fcb95253e5`.

The file-search tool returned no matches despite populated extracted text;
Python searches of the extracted pages located the passages below. No negative
conclusion rests on that failed search. The web PDF reader returned an access
error; successful curl downloads and local text extraction supplied the evidence.
Vendor PDFs remain local research files, not committed copies. An initial handoff
edit was rejected by the tool's diff-format detector; this replacement uses prose
rather than hyphen-prefixed lists. The rejected edit changed no file.

### Evidence and disposition

F5: Reference PDF p. 413, printed p. 3-66, `snddriver_set_volume`, specifies levels
0–43, with level 0 inaudible and 43 maximum. Speaker/headphone level changes leave
line-out unaffected. This independently supports an inaudible API endpoint at
level 0. It does not specify exact-zero samples, uniform 2 dB steps, or raw counts
above 43. Mapping count 43 to API level 0 still relies on the separately recorded
kernel observation, not this manual. The specification now makes that distinction.

Reference PDF p. 388, printed p. 3-41, `SNDSetVolume`, documents the narrower
higher-level API range 1–43. That range does not mean the driver lacks level 0.

F6: Reference PDF pp. 388 and 412, printed pp. 3-41 and 3-65, describes automatic
filter selection for emphasized formats; p. 412 describes restoration of prior
filter state afterward. These passages give neither 50/15 µs time constants nor
an analog transfer function. F6 remains unresolved.

**F5 is partially supported, not closed.** Inaudibility documented by the vendor
is distinct from exact digital silence in the model. No constant was changed to
reduce resemblance. No new F2–F4 evidence was obtained; F7 history is preserved.

### Verification and next work

`swift test --package-path Packages/MacXTBoard --filter NeXTKMSTests` exited 0:
build completed in 2.28 seconds; 20 tests passed in 0.039 seconds, with opt-in
benchmarks skipped. This checks the existing model, not physical attenuation or
filter parameters. Log: `/tmp/macxt-provenance-f5-manual-tests.log`;
SHA-256: `e94bf5de0f7d6b087dcb7435c63327c166c427b3252f0724b3f6cdfc0b18e698`.
No source/test implementation changed; prior guest matrices were not repeated.

Next: component/board documentation or independent measurements for F5's step
curve and raw mute behavior and F6's filter constants. F2 drive format and F3/F4
TMC semantics also remain open. No blocker to further documentation research is
known. Repository-wide originality remains unestablished. No parity destinations
were supplied; assumed none per this tab's existing record.


