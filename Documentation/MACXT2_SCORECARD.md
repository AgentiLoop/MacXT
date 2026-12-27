# MacXT versus MacXT2: disposition of the Previous audit findings

## Reference identity and scope

The available reference is sibling `MacXT_pre2`, commit
`c31a12b85dff24fa62e060590020d7450330c795`. Its manifest explicitly names the
package `MacXT2` and exports `MacXT2` and `MacXT2Headless` (`Package.swift:8–14`).
There was no sibling directory named `MacXT2` at the checked path. This report
uses that available reference, not an assumed newer checkout or release.

MacXT started at `89a0c5e`; active pins remain Core `43117e4`, Chips `fbeb829`,
Host `f95149a`. This follow-up evaluates the unresolved behavioral matches from
`PREVIOUS_AUDIT.md`, not every processor instruction or every file again.
No production code, dependency pins, reference source, user media, licenses,
repository visibility, or published branches were changed.

**Conclusion:** MacXT2 confirms the identified behavioral differences. It does
not erase the matches with Previous or establish independent origin. Prefer its
applicable behavior, but do not blindly substitute its implementation or every
policy. Caps Lock remains explicitly accepted.

Paths below: `C/` means `.build/checkouts/MacXTChips/`; `K/` means
`.build/checkouts/MacXTCore/`; `R/` means `../MacXT_pre2/`.

## Executed SCSI comparisons

A temporary Release executable imported the actual pinned `SCSITargetKit` and
compiled a byte-identical copy of MacXT2's self-contained `SCSITarget.swift` in
an isolated target. Both reference-file SHA-256 values were
`ff8ef9e7b60a3a839962d1df71b191368375f6181b83a1eec6da3e7b6226c5f4`.
The resolved Host dependency matched MacXT's `f95149a` pin. This avoided changing
MacXT2's manifest or building its unrelated local processor dependencies.

Only a new 4096-byte synthetic image under `/tmp/macxt2-scorecard/media-<UUID>`
was used; the harness removes it on exit. This is command-level device testing,
not a full guest/driver/controller integration test. All comparison assertions
passed with exit 0.

| Case | MacXT | MacXT2 | Interpretation |
| --- | --- | --- | --- |
| Empty CD drive, MODE SENSE(6) | GOOD, 12 bytes | CHECK CONDITION | Real policy difference, not just a documentation claim. |
| INQUIRY after insertion | GOOD | GOOD | Both answer; MacXT2 preserves queued change attention. |
| REQUEST SENSE before TEST UNIT READY | GOOD | GOOD | Does not consume MacXT2's queued medium-change attention. MacXT2 still reports the earlier empty-drive error here; insertion does not clear that retained sense. |
| First TEST UNIT READY after insertion | GOOD | CHECK CONDITION; subsequent sense 6/0x28 | MacXT2 announces changed media once. |
| Second TEST UNIT READY after consuming sense | GOOD | GOOD | Both ready after attention delivery. |
| TEST UNIT READY after reset | CHECK CONDITION, sense 6/0x29 | CHECK CONDITION, sense 6/0x29 | Existing reset contract agrees. Preserve it. |
| Writable disk, FORMAT UNIT with no format data | GOOD | CHECK CONDITION, sense 5/0x20 | MacXT2 does not implement this command; rejection is not a working formatting implementation. |
| REQUEST SENSE with allocation length zero | 0 bytes | 4 bytes | Counterexample to adopting every MacXT2 rule blindly. |

Reproduction artifacts (temporary, not committed reference code):
`/tmp/macxt2-scorecard/Package.swift`, `Sources/Scorecard/main.swift`, the copied
`MacXT2SCSI.swift`, and `results.log`.
Command: `swift run --package-path /tmp/macxt2-scorecard -c release Scorecard`.
The log's generic byte formatter labels bytes 2/12 as sense even on INQUIRY;
those INQUIRY labels are not interpreted as sense data in this report.

### SCSI dispositions

1. **Prefer MacXT2's later-disc-change notification.** Current insertion clears
   sense but has no media-change queue (`C/Storage/Sources/SCSITargetKit/SCSITarget.swift:96–103`).
   Reference insertion queues 0x28, while reset queues 0x29
   (`R/Sources/NeXTHardware/Devices/SCSITarget.swift:64–69,100–117,144–167`).
   A production change needs separate initial-media, swap, reset-after-swap,
   INQUIRY, REQUEST SENSE, and repeated-command tests. Current initialization
   calls `insert` (`C/.../SCSITarget.swift:75–79`), whereas reference initialization
   starts with reset attention (`R/.../SCSITarget.swift:64–79`); a mechanical
   change to `insert` alone would mix different lifecycle paths.
2. **Empty-drive MODE SENSE is confirmed different, not automatically settled as
   a hardware defect.** Current constructs parameters without ready-media checking
   (`C/.../SCSITarget.swift:142–147`); reference's no-disc gate rejects it
   (`R/.../SCSITarget.swift:148–150`). Changing this also changes the contract
   documented by the existing Chips review (`PREVIOUS_COMPARISON_CHIPS.md:73`).
   Establish the intended guest compatibility contract before changing it.
3. **FORMAT UNIT remains a policy decision.** Current writable-media no-op is
   `C/.../SCSITarget.swift:154`; MacXT2's handler falls through to invalid command
   (`R/.../SCSITarget.swift:252–255`). Prefer honest unsupported reporting if that
   is the chosen contract, but reference omission does not prove that the existing
   no-op is a copied implementation or a hardware error. No disk-format fix is claimed.
4. **Keep the current zero-allocation REQUEST SENSE behavior for this pass.** It
   explicitly cites its SCSI-2 contract (`C/.../SCSITarget.swift:172–178`); MacXT2
   returns four (`R/.../SCSITarget.swift:165–167`). This difference was reproduced,
   but the standard itself was not independently re-read during this task.
5. **Do not silently replace disk geometry.** Current uses 32 KiB tracks/four heads
   (`C/Storage/Sources/SCSITargetKit/ModeParameters.swift:12–15,61–70`); MacXT2 uses
   32 sectors/64 heads (`R/.../SCSITarget.swift:190–207`). The prior review records
   supporting guest measurements for current geometry (`PREVIOUS_COMPARISON_CHIPS.md:56`).
   Those measurements were not repeated here.

## Display and floppy: source-confirmed, not executed in this pass

| Finding | Current evidence | MacXT2 evidence | Disposition |
| --- | --- | --- | --- |
| NeXTdimension palette bypass | `K/Sources/MacXTCore/MetalDisplay.swift:103–106` uploads RGBX | `R/Sources/NeXTHardware/DisplayFrame.swift:131–153` maps each RGB channel through its palette | Prefer palette-aware output. Before shipping, test nonidentity palettes, palette-only changes, blanking and reset. Identity-palette images alone cannot test this distinction. |
| Floppy result IRQ | `C/Floppy/Sources/Intel82077/Floppy.swift:186–190` clears after last byte | `R/Sources/NeXTHardware/Devices/FloppyDiskController.swift:171–175` clears on first byte | Prefer reference contract after a result-phase regression and hardware applicability check. No live interrupt sequence was run. |
| Short floppy WRITE | `C/.../Floppy.swift:381–383,416–431` waits for a full sector and abandons on no progress | `R/.../FloppyDiskController.swift:459–472` writes a zero-padded nonempty partial sector, then reports overrun | Reference differs concretely; validate underrun semantics before any write-policy change. Zero-byte and FORMAT cases are distinct. |
| End-of-track result address | `C/.../Floppy.swift:351–356,388–389` reports retained cylinder/incremented sector | `R/.../FloppyDiskController.swift:494–518` resets sector, handles multitrack head transition, then advances cylinder | Follow the applicable result case, not a blanket increment. Reference cites Intel table 6-6; that table was not independently checked in this task. |
| Caps Lock | `K/Sources/MacXTCore/MetalDisplay.swift:177–182` maps to Shift | `R/Sources/MacXT2/MacKeyMap.swift:30–38` ignores it | Keep current behavior as explicitly requested. |

## What is settled, and what is not

- **Settled by source inspection:** MacXT2 differs on the palette and the three
  listed floppy policies. These are not hypothetical reference differences.
- **Settled by execution:** media-change attention, empty MODE SENSE, FORMAT UNIT,
  reset attention agreement, and zero-allocation REQUEST SENSE behave as above.
- **Not settled:** complete hardware correctness, driver compatibility, original
  authorship, full reference independence, every processor/networking path, or
  publication clearance. Existing hardware/protocol matches documented in
  `PREVIOUS_AUDIT.md` are not grounds for cosmetic rewriting.
- **No fixes shipped:** this request was comparison. Adopting the preferred
  reference behaviors is separate implementation work requiring regressions and
  updated package pins. No claim is made that the remaining Previous matches
  have been eliminated.
