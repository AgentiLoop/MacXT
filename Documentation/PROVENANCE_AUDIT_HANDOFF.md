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
conclusion rests on that failed search. Successful curl downloads and local text
extraction supplied the evidence. The earlier assertion of a web PDF reader access
error lacked supporting execution evidence and has been removed.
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

## F2–F6 implementation replacements — December 20, 2026, 21:38 EST

Starting revision: `4d5ca91`; implementation and test commits end at `ff2bb89`.
This pass implements the user's explicit request to rewrite all five flagged areas;
it is not another documentation-only pass. Previous source, comparison extracts
and legacy comparison harnesses were not opened, fetched, searched or executed.
Inputs were this handoff, the existing OpticalECC/TMC/KMS Markdown specifications,
and MacXT's own implementation and tests. No new manufacturer research, physical
measurement, guest disassembly or drive-media capture was performed in this pass.
The vendor-manual evidence above is retained, not represented as new research.

### Implementation record

Paths below are relative to the repository root; line references are at `ff2bb89`.
The existing specifications remain the behavioral contract, with their limitations.
This section records the new implementations separately from that contract.

| ID | Implementation and commit | Preserved behavior and unresolved basis |
|---|---|---|
| F2 | `f605c28`, `Packages/MacXTChips/OpticalECC/Sources/OpticalECC/ReedSolomon.swift:9–99`: polynomial-basis byte-pair products and reciprocals, generator expanded from four roots, polynomial-division encoding, and correction by checking one- and two-position error supports against four equations before mutation. | The 65,536-byte product table replaces log-table arithmetic. Polynomial `0x11D`, roots `[1,2,4,8]`, 32×32/36×36 layout and column/row processing order remain compatibility assumptions (`:17,37,101–120`), not independently verified real-drive parameters. Public divide-by-zero behavior is retained (`:23–34`). |
| F3 | `ecceaed`, `Packages/MacXTBoard/NeXTTurboMemoryController/Sources/NeXTTurboMemoryController/TMC.swift:9–11,33,49–51`: four control-byte lanes with explicit writable masks instead of a packed control word. | Byte 18 still clears bit 2. The mask `[FF,FF,FB,FF]` is explicitly compatibility readback, not a verified parity-field definition. |
| F4 | Same commit and file, `:13–14,35,55–60,67–79`: separate configuration and retrace-pending state, composed on reads; retrace, acknowledgement and reset update those states explicitly. | A video write clears pending readback; only bit-0-set writes release the board IRQ. The zero-ACK split remains an unverified hardware assumption. |
| F5 | `020d3b8`, `Packages/MacXTBoard/NeXTKMS/Sources/NeXTKMS/KMS.swift:110–116,328–335`: precomputed API-level gain table interpolating -84…0 dB over levels 1…43, indexed by the decoded raw count. | This preserves the 2 dB spacing and digital silence for counts 43…63. Vendor level-zero inaudibility does not establish exact-zero samples, uniform spacing or the out-of-range extension. |
| F6 | Same commit and file, `:108,118–121,211–214,349–356`: one-state trapezoidal low-pass plus direct feedthrough in place of the two-history recurrence. | For `r=15/50`, the model is `H(s)=r+(1-r)/(1+s*50µs)`. The 50/15 µs constants remain assumptions. State resets on playback restart, freezes during bypass and advances while muted. Equivalent model realization is not new hardware evidence. |

No constants were changed merely to make output different. These are implementation
replacements that preserve the documented compatibility model; they do not remove
the behavioral resemblance identified by the historical audit. In particular, using
an existing specification that describes prior code is not independent derivation.
No attribution or F7 historical qualification was removed. No repository-wide
originality, clean-room certification or absence-of-resemblance claim is made.

### Added regression coverage

| Commit | Test location | Checks |
|---|---|---|
| `a2c1cdc` | `Packages/MacXTChips/OpticalECC/Tests/OpticalECCTests/ReedSolomonTests.swift:95–138` | Strided codeword equations using separate arithmetic, all 630 equal-magnitude error pairs, and unchanged input for the selected rejected three-error case. This is not a guarantee that every larger error pattern is detected. |
| `9f7d1a6` | `Packages/MacXTBoard/NeXTTurboMemoryController/Tests/NeXTTurboMemoryControllerTests/TMCTests.swift:51–79` | All 256 byte values in each control lane; all video writes, retrace/reset transitions and unrelated interrupt preservation. |
| `ff2bb89` | `Packages/MacXTBoard/NeXTKMS/Tests/NeXTKMSTests/KMSTests.swift:375–425` | Every raw count and channel selection; 2,048 deterministic random stereo frames against the documented recurrence, including bypass, mute and restart, within one sample unit. Existing sound checksum vector remained unchanged. |

### Executed verification and blocker

Focused test commands use `swift test --package-path` with the relevant package and
`--filter OpticalECCTests`, `NeXTTurboMemoryControllerTests` or `NeXTKMSTests`.
Runner totals below include its reported skipped opt-in benchmark cases; no benchmark
was run. These tests verify the model, not physical hardware or historical origin.

| Check | Observed result | Local log |
|---|---|---|
| OpticalECC focused suite | Reported 7 tests passed in 0.257 s; benchmark skipped | `/tmp/macxt-rewrite-f2-expanded.log` |
| TMC focused suite | Reported 7 tests passed in 0.382 s; benchmark skipped | `/tmp/macxt-rewrite-f34-expanded.log` |
| KMS focused suite | Reported 22 tests passed in 0.032 s; opt-in benchmarks skipped | `/tmp/macxt-rewrite-f56-expanded.log` |
| `swift test --package-path .` | Reported 388 tests passed in 61.328 s; opt-in cases not enabled | `/tmp/macxt-rewrite-root.log` |
| Release `romSoundDiagnostics` with both ROM environment variables as above | Four cases/eight ROM boots passed in 45.578 s. Every control produced zero samples; enabled non-turbo runs produced 23,168 samples/6,768 nonzero, turbo runs 8,192/4,084. Cube diagnostic text included ECC and `test passed`. | `/tmp/macxt-rewrite-rom.log` |
| Release `guestAlertPlayback`, NeXTSTEP disk and both ROM variables as above | Exit 1 during build: `/Users/toddbruss/Documents/GitHub/I860/Sources/FloatingPoint.swift:58–59` references missing `MultiplierUnit`. No playback case ran. | `/tmp/macxt-rewrite-playback-nextstep.log` |

The final guest command could not rebuild the current dependency tree despite the
earlier passing root/ROM runs. The I860 source was not modified by this task. The
OPENSTEP playback command was not attempted against the same broken build; neither
guest playback matrix is claimed to pass after these replacements. Earlier F1
playback results above predate these implementation changes and do not close this gap.
No stale executable was substituted for a successful current-source build.

SHA-256 of the local logs in table order (not committed fixtures):

| Log suffix after `/tmp/macxt-rewrite-` | SHA-256 |
|---|---|
| `f2-expanded.log` | `6a36462bd96f6fa81b3eca7fed3fe7fd3785d26fe5a6a32d1defb9d23278ad76` |
| `f34-expanded.log` | `9496dbaff9cfa49248003858c5974f30df03c88889d6699ea12de9827cd53b08` |
| `f56-expanded.log` | `e60077caca068f044844bbfd074bfd465df9620a2a1c45dd7ff3001478f7ecdd` |
| `root.log` | `74f35a468362ad79ccb7bd85f9576823d5bfb6dfafeab8da5407b9b04707fc53` |
| `rom.log` | `0cb0f38035e34ddedd456c59b412c799e9a33ec515b2c551832be35239440ed4` |
| `playback-nextstep.log` | `327067f93ac0a90096156c079ec4f2ee402d0ec814b9bd9a2f8caaf112621f94` |

The ECC replacement uses a larger product table and an exhaustive pair search;
no production throughput or performance-equivalence claim is made. Dedicated
benchmarks, real-media compatibility and physical audio fidelity were not verified.

**Disposition:** F2–F6 implementation rewrites and focused regression coverage are
committed. Independent hardware/format support remains unresolved; guest playback
revalidation is blocked by the dependency build failure. The overall originality
goal is not established. No further speculative behavioral changes are justified
by this record. The unsupported web-reader-failure statement in the earlier manual
section and project memory was corrected without changing the manual evidence.

## Follow-up: playback, ECC benchmark and F5 correction

The following supersedes the earlier playback blocker, but separates successful
pre-correction runs from the unexecuted post-correction tests. No Previous source
or comparison harness was consulted; this task changed no DSP or I860 source.

### Completed before the mute-boundary correction

MacXT was `9ccb264bab8c00a8b62844a09ae4ea5055315752`; observed I860 HEAD was
`0da820a11bcdea4a4826395d30830f092f379fb8`. MultiplierUnit was present in
`I860/Sources/FloatingPointMultiplier.swift:17`. Release builds succeeded without
a dependency edit. The cause of the earlier missing-symbol failure is unknown.

Both playback runs used `swift test -c release --filter guestAlertPlayback`,
`MACXT_SOUND_ROM` = `roms/68040/Rev_2.5_v66.BIN`, `MACXT_SOUND_TURBO_ROM` =
`roms/68040 (turbo)/Rev_3.3_v74.BIN`, and `MACXT_PLAYBACK_HD` = the disk below
under `boot/` (absolute paths passed).

| Check | Observed result | Log under `/tmp/` |
|---|---|---|
| `nextstep33-hd.img` | Four boards passed in 95.489 s; build 111.15 s. Each alert: 6,784 samples / 6,768 nonzero. | `macxt-followup-playback-nextstep.log` |
| `openstep42-hd.img` | Four boards passed in 76.376 s; build 81.33 s. Each alert: 23,296 samples / 23,140 nonzero. | `macxt-followup-playback-openstep.log` |
| ECC benchmark | 5,000 iterations per phase: encode 0.144395 s, clean decode 0.071034 s, damaged decode 0.060021 s; checksum 681553. | `macxt-followup-ecc-benchmark.log` |

All control/quiet intervals produced zero samples; all 16 alerts produced nonzero
samples. These runs precede `c1328ba` and do not validate its mute-boundary change.
Benchmark command: `MACXT_ECC_BENCHMARK=1 swift test -c release --package-path
Packages/MacXTChips --filter reedSolomonBenchmark`. One synthetic run supplies
neither performance equivalence nor real-media compatibility.

| Log suffix after `/tmp/macxt-followup-` | SHA-256 |
|---|---|
| `playback-nextstep.log` | `376166b79db5d69d7cc557f07528e4fb5fb39ed37199746f90c23346362fd15f` |
| `playback-openstep.log` | `a00185cc58f24367b551e44864b5bf61396e4a4b18d3662d9bc683452fba7328` |
| `ecc-benchmark.log` | `581943f56cc37f39c677b2189edff29887162c9f3d7e97e050f0ab5446970a29` |

### F5 manufacturer evidence and changes

Source: NeXT *Spec,Asic,Monitor*, document 1162.00, production release
November 13, 1990, sheets 11 and 14:
`https://www.nextcomputers.org/NeXTfiles/Docs/Hardware/Monitor_ASIC/ASIC-2.pdf`.
The PDF and both page images were directly retrieved and inspected. Earlier
unsupported citation claims are not relied upon. Shell download failed with
HTTP 403 (curl exit 56); no local PDF fingerprint is claimed.

Sheet 11 specifies 2 dB fine steps and 8 dB coarse steps through coarse code 9;
coarse code 10 means infinite attenuation, supporting mute at raw counts 40...43.
Sheet 14 section 6.0 connects the serial-pin and volume-byte paths. Silence for
unspecified counts 44...63 remains policy, not measured hardware behavior.

| Commit | Location | Change |
|---|---|---|
| `c1328ba` | `Packages/MacXTBoard/NeXTKMS/Sources/NeXTKMS/KMS.swift:110–118` | Derive gain from coarse/fine fields; counts 40...42 now mute rather than attenuate finitely. |
| `b6e07da` | `Packages/MacXTBoard/NeXTKMS/Tests/NeXTKMSTests/KMSTests.swift:328–332,378–393` | Check four mute counts via pins and update all-count/channel expectations. |
| `166311d` | `Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md:218–235` | Record source and policy limits. |

### Post-correction verification limits

`swift build --package-path Packages/MacXTBoard` passed in 2.27 s after the
implementation edit (`/tmp/macxt-f5-manual-build.log`). The focused test command
failed compiling DSP, including `DSP/Sources/DSP/DSP.swift:434` at
`resumeFromStop()` (`/tmp/macxt-f5-manual-tests.log`). DSP had an existing modified
`Sources/DSP/DSP.swift`; it was left untouched.

`swift build --package-path Packages/MacXTBoard --target NeXTKMSTests` passed
in 1.91 s (`/tmp/macxt-f5-test-target-build.log`). The subsequent `swift test
--package-path Packages/MacXTBoard --skip-build --filter NeXTKMSTests` failed
loading the unrelated unsigned `NeXTDMATests.xctest` library
(`/tmp/macxt-f5-target-tests.log`). Compilation is not test execution. No passing
post-correction focused suite or playback matrix is claimed.

**Remaining:** obtain a buildable dependency tree without overwriting concurrent
DSP work, run the updated KMS suite and both playback matrices. F2 real-media
format, F3 control-mask semantics, F4 acknowledgement behavior and F6 filter
constants remain unresolved. This lookup supports part of F5 only. Attribution
and historical qualifications are preserved; repository-wide originality is
not established.

## Final post-correction validation — December 20, 2026 (local EST)

This section supersedes the test-blocked status at lines 567–587. The updated
KMS suite and both guest playback matrices now pass after the F5 correction.
No implementation or test expectations were changed in this validation cycle.
Previous source, comparison extracts and comparison harnesses were not consulted.

### Revision and dependency record

MacXT HEAD at playback execution: `1a9d0b0f8facbfe82250f97966aaa1c1e1bb9f16`.
The initial MacXT worktree was clean. DSP HEAD observed before the checks was
`5ec82317b41f15bc637431caa701ba07dcb45427`; its status showed only an untracked
`Documentation/PROVENANCE_AUDIT_HANDOFF.md`. Dependency HEADs observed after the
checks were I860 `cd23300503a7a7dde6c258cde042f7a01048632d` and M68K
`e7c806b4934341cd1ba2317aff0fbc73f08ea131`. The I860/M68K status output contained
untracked handoff/test files; no dependency files were edited by this cycle.
These observations are not a claim that concurrent dependency activity was locked.
The earlier DSP compiler and unsigned-bundle failures did not recur; their cause
was not diagnosed or repaired by this task.

### Executed checks

The focused command was `swift test --package-path Packages/MacXTBoard --filter
NeXTKMSTests`. Each playback command was `swift test -c release --filter
guestAlertPlayback`, with `MACXT_SOUND_ROM` and `MACXT_SOUND_TURBO_ROM` set to
the absolute ROM paths recorded at lines 525–526, and `MACXT_PLAYBACK_HD` set to
the absolute path of the respective disk under `boot/`. Neither used `--skip-build`.

| Check | Observed result | Local log |
|---|---|---|
| Updated KMS suite | Runner reports 22 tests passed in 0.033 s, including serial attenuation, all-count/channel attenuation, and filter recurrence checks. | `/tmp/macxt-final-kms.log` |
| NeXTSTEP 3.3 playback | Four board cases passed in 40.343 s; release build 65.97 s. | `/tmp/macxt-final-nextstep.log` |
| OPENSTEP 4.2 playback | Four board cases passed; overall test run 75.288 s; release build 0.72 s. | `/tmp/macxt-final-openstep.log` |

Both guests passed on NeXTcube, NeXTstation Color, NeXTcube Turbo and NeXTstation
Turbo Color. All idle controls and post-alert quiet intervals contained zero
samples. All sixteen alerts produced nonzero samples: each NeXTSTEP alert had
6,784 channel samples / 6,768 nonzero; each OPENSTEP alert had 23,296 / 23,140.
These are regression observations, not hardware waveform measurements.

| Log | SHA-256 |
|---|---|
| `macxt-final-kms.log` | `cfda183167e1b87fd07cfeb7589b55e6cb9d6c929ea604cdd3a01e5b8d2f51b1` |
| `macxt-final-nextstep.log` | `91cf56f0708dd3bcc61b5ab411807b52bb9bd789f41bd6c9a9d41091c3b597c4` |
| `macxt-final-openstep.log` | `3aa7f8d3af4d238c0f45229bac611f1a81a9d2e830585a9cbb07975573ef2199` |

Logs remain temporary local execution records, not committed fixtures.

### Direct manufacturer check and research limit

In this cycle the web PDF reader successfully retrieved the NeXT monitor ASIC
manual at the URL recorded at line 551; page images for sheet 11 (PDF index 10)
and sheet 14 (index 13) were inspected directly. Sheet 11 gives 2 dB fine steps,
8 dB coarse steps through code 9, and infinite attenuation at coarse code 10.
Sheet 14 section 6.0 describes the serial attenuator controls and volume-byte
path. This is fresh support for F5's correction, not retrospective proof of the
previous cycle's claimed retrieval. Counts 44–63 remain an unspecified-range
silence policy. No local PDF download or checksum is claimed in this cycle.

The bounded web search used these three queries:
`site.bitsavers.org next turbo memory controller hardware manual`,
`site.nextcomputers.org NeXT optical drive error correction format manual`, and
`site.bitsavers.org NeXT monitor deemphasis filter`. Returned search material did
not establish the disputed optical field/layout, TMC mask/acknowledgement behavior
or filter constants. No other emulator implementation was opened or used. This
limited search does not establish that independent documentation is unavailable.
No unsupported parameter substitutions were made. The direct PDF/page inspection
above is supported by this cycle's retrieval; the earlier retrieval claim at
lines 552–554 is retained as historical text, not independently verified history.

**Disposition:** implementation replacements and the previously blocked final
regression checks are complete. F2 optical format, F3 control-mask semantics,
F4 acknowledgement behavior and F6 time constants remain explicitly unresolved
hardware-evidence questions. Passing tests does not close them or establish
independent historical origin. Attribution and historical qualifications remain
intact. Repository-wide originality cannot be certified from this work.

## Remaining-findings research: source qualification and F6 hardware boundary

This follow-up addresses F2, F3, F4 and F6 rather than repeating playback tests.
Acceptance requires independent evidence of the disputed parameters before any
behavioral correction. No Previous source, comparison extracts or emulator
implementation was opened. No source code, test expectations or dependency files
were changed. The initial MacXT status was clean.

### Retrieved evidence and rejected leads

| Finding | Retrieved material | Result and limitation |
|---|---|---|
| F6 | NeXT document 1162.00, `ASIC-2.pdf`, sheet 13, section 5.0; PDF text and page image inspected. | The sound-output interface is explicitly compatible with Philips SAA7320. Interface compatibility alone does not identify the populated analog network or prove a filter transfer function. |
| F6 | Philips SAA7320 development data, January 1988, PDF page 7 / printed page 763, “De-emphasis and low-pass filter”; PDF text and page image inspected. | DEC pin 34 switches an external capacitor network into both integrator feedback paths. This supplies a concrete hardware reason that identifying the DAC alone cannot establish NeXT's 50/15 microsecond constants. The next required evidence is the actual monitor network/component values or a measured response. |
| F2 | `NeXT Magneto Optical Service Manual.pdf`, revision A2, November 2013, page 2. | The document explicitly identifies itself as community-generated and unaffiliated with NeXT/Apple. It was rejected as a manufacturer source; its repair diagrams were not used to derive the optical code or layout. |
| F3/F4 | `Cube33-01.pdf` and the Turbo_cube directory: web-reader retrieval failed. | No schematic index, document number, date, sheet contents or register semantics were verified. The preceding draft's claim to have inspected this index was unsupported and is withdrawn. |

Source URLs, recorded for reproducibility. The first three PDFs were retrieved;
the fourth is an unsuccessful retrieval lead, not inspected evidence. Archive
hosting alone does not establish manufacturer authorship.

`https://www.nextcomputers.org/NeXTfiles/Docs/Hardware/Monitor_ASIC/ASIC-2.pdf`

`https://www.nextcomputers.org/NeXTfiles/Docs/Hardware/Monitor_ASIC/SAA7320-Philips.pdf`

`https://www.nextcomputers.org/NeXTfiles/Docs/Hardware/NeXT%20Magneto%20Optical%20Service%20Manual.pdf`

`https://www.nextcomputers.org/NeXTfiles/Docs/Hardware/Schematics/Turbo_cube/Cube33-01.pdf`

### Retrieval failures and search scope

Shell retrieval of the N4000 A4 factory manual failed with HTTP 403 on both
www and non-www nextcomputers.org hosts. The Turbo_cube README failed with HTTP
403 through curl and the fetch tool. The www Bitsavers NeXT directory also
returned HTTP 403 through curl. The web reader subsequently retrieved the ASIC,
Philips DAC and community optical-service PDFs above. Screenshots of ASIC sheet
13 and Philips PDF page 7 were inspected. Web retrieval of the N4000 A4 manual,
Turbo_cube directory and Cube33-01 PDF failed. No directory-listing inspection,
local PDF download or checksum is claimed. The preceding draft overstated the
retrieved material; this replacement records only confirmed tool results.

The verified search queries were:
`NeXT optical disk OSP error correction format manufacturer -Previous -emulator -github`,
`NeXT TMC register parity control specification -Previous -emulator -github`, and
`NeXT N4000 monitor schematic deemphasis SAA7320`.
Returned material did not establish the disputed format, register semantics or
filter constants. Secondary articles, forum discussions and an optical-drive
court-case result were not adopted as implementation specifications. The earlier
draft's broader search account is withdrawn. These bounded searches do not prove
that independent documentation is unavailable.

Two file-listing attempts also failed (the recursive Markdown pattern returned
no matches; a bare wildcard was rejected). Neither result was treated as proof
that supporting specifications are absent.

### Disposition and concrete closure requirements

| Finding | Status after this pass | Evidence needed to close it |
|---|---|---|
| F2 | Optical field, roots, byte placement and processing order remain unverified. | An independently sourced OSP/drive-format specification or provenance-known raw media codewords sufficient to distinguish those choices. A round trip through MacXT is not independent evidence. |
| F3 | Control-byte mask remains an assumption. | A TMC register definition or real-hardware readback observations for the disputed byte/bit, including reset and write conditions. |
| F4 | Pending-readback versus asserted-IRQ behavior remains an assumption. | A TMC acknowledgement specification or hardware observations of both readback and IRQ after bit-0-clear and bit-0-set writes. |
| F6 | DAC interface and external-network mechanism now have direct manufacturer support; numerical constants remain unverified. | A legible, provenance-qualified monitor audio schematic with component values and applicable board revision, or independent frequency-response measurements. |

No evidence obtained in this pass justifies replacing the existing constants or
state transitions. No implementation correction or new test execution is claimed.
Earlier passing regression results remain historical results, not fresh runs.
The remaining findings are still open; this section records a narrowed F6 evidence
gap and rejects unsuitable source leads rather than declaring originality achieved.


## Follow-up: Canon source inspection and access blockers

Acceptance still requires an independent specification of the disputed parameters
or hardware observations before changing behavior. No Previous source or comparison
harness was opened or executed in this follow-up. No hardware measurement was made.

### Verified manufacturer material

The web reader retrieved the 73-page archive PDF below. PDF pages 22 and 23
(zero-based screenshot indices 21 and 22; printed pages 20 and 21) were inspected
as page images. Both display Canon branding; archival custody is not authenticated.

`https://www.blackholeinc.com/docs/NeXT%20Service%20Manual%202%20Sections%204%205%206%20good%20Newby%20Stuff%21_OCR.pdf`

Section 7.3.1 specifies OM-500D geometry: 1,024 bytes per sector and 16 sectors per
track. Section 7.3.2 describes the separate OM-C10 controller, whose continuation
lists cross-interleave Reed-Solomon product-code correction. These two pages do
not define the field polynomial, roots, parity placement or processing order,
or establish applicability of the OM-C10 format to NeXT's OSP. F2 remains open.
This source supports limited hardware context, not replacement optical parameters.

### Verified retrieval failures

The web reader returned accessibility errors for these two individual PDFs:

`https://www.nextcomputers.org/NeXTfiles/Docs/Hardware/Schematics/Turbo_cube/Cube33-02.pdf`

`https://www.nextcomputers.org/NeXTfiles/Docs/Hardware/Schematics/NeXT4000MonitorFactoryManual/N%204000%20Service%20Manual.pdf`

The shell results in this task also show HTTP 403 and curl exit 56 for the N4000
PDF and the non-www Turbo_cube/Cube33_Schematics.README. No local download or
checksum is claimed. These failures do not prove the documents are unavailable
elsewhere, but neither provides TMC semantics or monitor component values.

### Evidence-record correction

The earlier chat claim that Turbo schematics were accessible is withdrawn.
The preceding draft also listed nine search queries and four additional directory
retrieval failures without corresponding tool results in the available record.
Those execution claims are withdrawn rather than treated as verified research.
The Canon PDF and its two page images were retrieved in this continuation; this
supports the bounded observations above, not the earlier unsupported citations.

### Disposition

F2, F3, F4 and F6 remain open under the closure requirements at lines 725–728.
No supported behavioral correction was established. No implementation, test or
dependency files were changed; no tests were rerun. This is an evidence-record
update, not completion of the user's provenance goal or an originality certificate.
Closing the findings still requires the missing format/register/monitor documents
or independently obtained hardware/media observations.
