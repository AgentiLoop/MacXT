# MacXT: repository-wide Previous audit

## Verdict and scope

**MacXT still shares behavior with Previous. This audit does not establish copied
implementation, and it does not establish independent or clean-room origin.**
Name removal, package publication, and passing tests do not answer those questions.
No production code, dependency pins, licenses, notices, or repository visibility
were changed during this audit. Caps Lock is accepted by the owner and is not a
requested fix.

This is a whole-inventory automated scan plus targeted manual source comparison,
not a fresh function-by-function semantic audit of all source files. Two attempted
read-only subagents failed before doing any work (no LLM service); no delegated
review is counted. The direct review below was performed by the parent agent.

### Snapshots

- MacXT: `f462d200998b3e89d1543ea0689b8528c0aef714`.
- MacXT_pre2: `c31a12b85dff24fa62e060590020d7450330c795`.
- Previous: existing SVN r1897 export from the preceding extraction task,
  `/tmp/macxt-core-extraction/previous-r1897-src`. This audit reused that export;
  it did not independently re-export or establish whether r1897 is the latest release.
- All 11 dependency checkout HEADs matched `Package.resolved` exactly.
- Root `Package.swift:15–26` consumes remote Core and Machine. The executable
  entry point delegates to Core (`Sources/MacXT/MacXTApp.swift:1–9`). Tracked
  legacy `Packages/` files were scanned too, but are not equivalent to the active
  dependency graph. Stale `.build/checkouts/I860` and `DSP` directories were not
  counted as active dependencies.

## Inventory and text scan

Counts are tracked files at those snapshots, not just shipping production source.
The word scan is case-insensitive `previous` as a whole word, with additional
emulator URL/name forms. Ordinary English and variable names are included in the
raw counts; they are not automatically references to the emulator.

| Repository | Pin | Files | UTF-8 text | Swift | Matching lines |
| --- | --- | ---: | ---: | ---: | ---: |
| MacXT | f462d20 | 327 | 286 | 192 | 233 |
| DSP56003 | 03ec217 | 33 | 33 | 29 | 5 |
| i860Xp | 788b6b5 | 111 | 111 | 92 | 0 |
| M68K | 813e75b | 88 | 88 | 83 | 2 |
| MacXTBoard | 59c40f8 | 120 | 120 | 50 | 0 |
| MacXTChips | fbeb829 | 106 | 106 | 54 | 0 |
| MacXTCore | 43117e4 | 37 | 37 | 33 | 31 |
| MacXTDimension | e0daefe | 23 | 23 | 14 | 0 |
| MacXTHost | f95149a | 66 | 66 | 39 | 0 |
| MacXTMachine | 107295f | 48 | 48 | 42 | 0 |
| MacXTPlus | ad0de8e | 132 | 132 | 81 | 0 |
| MacXTServices | 6405dbf | 48 | 48 | 34 | 32 |
| **Total** | | **1,139** | **1,098** | **743** | **303** |

The other 41 files are binary assets in MacXT. All 1,139 files were compared by
whole-file bytes with the 412 files in the Previous export: **zero identical
nonempty files**. A second comparison checked 766 candidate source/script files
against 370 Previous source/script files: **zero matching six-line windows** under
this particular rule: normalize whitespace, skip lines shorter than 18 characters
or containing no letters, then compare six successive retained lines totaling at
least 180 characters. This is a narrow exact-text detector, not a translated-code,
renamed-code, control-flow, or legal originality detector. Shorter shared text is
not ruled out.

Interpretation of hits:

- MacXT's provenance/comparison documentation and `NOTICE:66–68` deliberately
  discuss Previous. Those are audit records, not executable dependency imports.
- Core's comparison report and README contain the named references; its production
  Swift scan returned none. Services also retains a Previous comparison report.
- DSP's four code hits are a local variable (`DSP56K.swift:1245–1250`); its fifth
  is ordinary wording about older clock accounting (`Tools/Performance/README.md:98`).
- M68K's two hits concern a prior privilege and prior test
  (`Sources/M68K/M68KBus.swift:47`, `Sources/M68KSingleStep/main.swift:252`).
- The root guest hit means restoring an earlier device
  (`Guest/WindowShade/WindowShadeWraps.psw:48`).
- A supplemental source-text search for Hatari, WinUAE, UAE, ARAnyM, or the phrase
  “Previous emulator” returned no lines in the scanned code/script extensions.
  Absence of those words is not an origin guarantee.

Raw scan artifacts and the executable detector are in `/tmp/macxt-previous-audit/`:
`inventory.json`, `files.json`, `hits.json`, `scan_similarity.py`, `similarity.json`,
`binary-inventory.json`, and `helper.json`. Temporary artifacts may not survive a
reboot; this report preserves the method, snapshot IDs, results, and findings.

## Current matches where pre2 differs

These are source-level findings, not newly reproduced runtime failures. Package
paths below are relative to `.build/checkouts/`; `P/` denotes the Previous export,
and `R/` denotes `../MacXT_pre2/`.

### 1. NeXTdimension display bypasses the palette

Core uploads raw RGBX (`MacXTCore/Sources/MacXTCore/MetalDisplay.swift:103–106`).
Previous converts raw framebuffer pixels (`P/gui-sdl/sdlscreen.c:133–151`). Pre2
indexes its three palette channels (`R/Sources/NeXTHardware/DisplayFrame.swift:139–153`).
This is a verified shared policy, not an assertion that their pixel offsets or
whole display implementations are identical. Palette updates/redraw need tests
before adopting pre2's behavior.

### 2. SCSI disc insertion does not queue medium-change attention

Current insertion assigns the medium and clears sense
(`MacXTChips/Storage/Sources/SCSITargetKit/SCSITarget.swift:96–103`). Previous clears
sense on insertion (`P/scsi.c:1079–1089`). Pre2 queues medium-may-have-changed and
consumes it on a later eligible command
(`R/Sources/NeXTHardware/Devices/SCSITarget.swift:100–104,144–147`). Distinguish
initial setup, reset attention, and a later disc swap in any regression test.

### 3. Floppy interrupt clears after the final result byte

Current clears when its result queue empties
(`MacXTChips/Floppy/Sources/Intel82077/Floppy.swift:186–190`); Previous does so when
`result_size` reaches zero (`P/floppy.c:820–824`). Pre2 clears on the first result
read (`R/Sources/NeXTHardware/Devices/FloppyDiskController.swift:171–175`). Hardware
applicability and result-phase interrupt tests remain necessary.

### 4. Incomplete floppy write is abandoned rather than zero-filled

Current requires the full sector and returns overrun if DMA stops supplying bytes,
before writing (`MacXTChips/Floppy/Sources/Intel82077/Floppy.swift:381–383,416–431`).
Previous stops its filling state when DMA makes no progress
(`P/floppy.c:1029–1037`). Pre2 zero-fills a nonempty short sector, writes it, and
then reports overrun (`R/Sources/NeXTHardware/Devices/FloppyDiskController.swift:459–472`).
This is only the incomplete WRITE path; FORMAT and zero-byte cases must not be
collapsed into the same policy. No disk was modified to reproduce this finding.

### 5. End-of-track result retains the cylinder and advances the sector

Current increments the sector and reports its current cylinder/sector
(`MacXTChips/Floppy/Sources/Intel82077/Floppy.swift:351–356,388–389`). Previous's
read-sector path also increments the sector then reports the existing cylinder
(`P/floppy.c:393–402,935–942`). Pre2 sets sector 1 and advances the cylinder at the
end of its relevant track sequence
(`R/Sources/NeXTHardware/Devices/FloppyDiskController.swift:498–513`). Multi-track,
normal-end, and overrun cases require separate tests; this is not full equivalence.

### 6. SCSI permissive command cases

Current MODE SENSE builds a response without its media-ready gate
(`MacXTChips/Storage/Sources/SCSITargetKit/SCSITarget.swift:142–154`). Previous's
MODE SENSE body likewise builds parameters and returns good
(`P/scsi.c:764–790,850–864`). Pre2's no-disc gate rejects MODE SENSE
(`R/Sources/NeXTHardware/Devices/SCSITarget.swift:148–150`). The older Chips report
records this as a deferred compatibility choice (`PREVIOUS_COMPARISON_CHIPS.md:73`).
This pass inspected the handler, not every Previous dispatch precondition.

For the supported no-format-data, writable-media case, current FORMAT UNIT is a
no-op success (`SCSITarget.swift:154`); Previous also succeeds without formatting
when FMTDATA is unset (`P/scsi.c:866–884`). Pre2 has no matching handler and falls
through to invalid command (`R/Sources/NeXTHardware/Devices/SCSITarget.swift:252–255`).
Do not generalize this to all FORMAT requests: Previous aborts its format-data
case, and current command validation/write-protection differs.

### 7. Caps Lock — accepted, leave unchanged

Current maps Caps Lock to Shift (`MacXTCore/Sources/MacXTCore/MetalDisplay.swift:177–182`).
The existing Core report records the same Previous mapping and pre2 ignoring it
(`MacXTCore/Documentation/COMPARISON.md:119–124`). The owner explicitly accepted
this behavior. The reference key maps were not re-audited in this pass.

## Shared interfaces/behaviors that are not grounds for cosmetic rewriting

- **1120×832, 2-bit grayscale, RGB444:** current Host screen size/shader
  (`MacXTHost/GuestScreen/Sources/GuestScreen/ScreenSize.swift:13`,
  `MacXTHost/EmulatorDisplay/Sources/EmulatorDisplay/MetalDisplay.swift:50–56`),
  Previous (`P/gui-sdl/sdlscreen.c:26–27,69–78`), and pre2
  (`R/Sources/NeXTHardware/DisplayFrame.swift:73–74,90–100,117–124`) agree on these
  format rules. Implementations use different expressions/APIs.
- **Boot command letters sd/fd:** current
  `MacXTPlus/StartupDisk/Sources/StartupDisk/StartupDisk.swift:51`, Previous
  `P/rtcnvram.c:970–984`, and pre2 `R/Sources/MacXT2/SettingsWindow.swift:78–81` agree.
- **NFS v2 / mount v1:** current Core registration
  (`MacXTCore/Sources/MacXTCore/SharedFolderIntegration.swift:26–28`) and Previous's
  program definitions/registrations (`P/slirp/rpc/nfs.h:8–9`, `mount.h:6–7`,
  `rpc.c:49–51`) agree. Pre2 has the same program numbers but a different mount
  port (`R/Sources/NeXTNetwork/FileServer.swift:22–25`); the earlier report records
  version agreement (`MacXTCore/Documentation/COMPARISON.md:49`).
- **Bridge destination filter:** current accepts guest unicast or group addresses
  (`MacXTPlus/LANBridge/Sources/LANBridge/PacketFilter.swift:12–24`); Previous's
  pcap expression accepts the same classes (`P/enet_pcap.c:166–175`). This is a
  policy match across BPF/pcap implementations. The older review found no pre2
  physical bridge counterpart (`PREVIOUS_COMPARISON_PLUS.md:97`).
- **ROM repetition:** current masks ROM addresses across the first two 16 MiB
  windows (`MacXTMachine/Sources/MacXTMachine/BusAccess.swift:102–105`), matching
  pre2's decode (`R/Sources/NeXTHardware/NeXTMotherboard.swift:314–321`) and the
  corresponding Previous masking/mapping (`P/cpu/memory.c:286–302,1076–1080`).
  This was intentionally adopted from pre2, not something to remove to avoid a match.
- **Serial mask exception:** current forces bit 17 into the effective mask
  (`MacXTMachine/Sources/MacXTMachine/BoardRegisters.swift:180–183`); Previous's
  nonmaskable mask includes it plus other bits (`P/sysReg.c:590–607`). The Machine
  report records adopting only pre2's serial exception (`PREVIOUS_COMPARISON_MACHINE.md:20–26`).
  The current source was checked; pre2's interrupt source was not re-read this pass.

## Existing reviews: coverage is uneven

| Area | Evidence used and present disposition |
| --- | --- |
| Core | Prior 24-file review retained; palette checked afresh. Output-error/CPU-option/checksum/lifecycle findings remain recorded, but were not established as Previous matches (`MacXTCore/Documentation/COMPARISON.md:52–110`). |
| Machine | Current ROM/IRQ paths verified; existing report expressly excludes exhaustive CPU/register/patch review (`PREVIOUS_COMPARISON_MACHINE.md:40–50`). |
| Board | Report lists hardware-supported matches and pre2 substitutions for timer/KMS policies (`PREVIOUS_COMPARISON_BOARD.md:26–57`). This pass did not re-derive all register rules or rerun its hardware evidence. |
| Chips | Current SCSI/floppy candidates checked against both references above. Other retained uncertainties include optical-media field/roots/layout (`PREVIOUS_COMPARISON_CHIPS.md:59`); not resolved here. |
| Dimension | Current host-interrupt write masks bit 0 (`MacXTDimension/NeXTdimension/Sources/NeXTdimension/Dimension.swift:228`), consistent with the earlier documented pre2 substitution (`PREVIOUS_COMPARISON_DIMENSION.md:17–29`). Display palette issue resides in Core. |
| Host | Display format paths checked; audio mu-law agreement and media changes are prior-review evidence, not newly reproduced (`PREVIOUS_COMPARISON_HOST.md:17–30,69–91`). |
| Plus | Boot/bridge inspected; prior report explicitly lacks full browser implementation review (`PREVIOUS_COMPARISON_PLUS.md:88–101`). Guest patches and protocols were not exercised. |
| Services | Current NTP mode selection and BOOTP destination gate checked (`MacXTServices/UserModeNetwork/Sources/UserModeNetwork/GatewayServices.swift:47–60`, `GatewayUDP.swift:36–38`). Earlier report documents pre2 resolver substitution and unresolved validation/interoperability work (`PREVIOUS_COMPARISON_SERVICES.md:64–85,96–134,168–189`). Not all current network state machines were re-reviewed. |
| M68K | All 88 tracked files scanned; README/manual caveats and bus interface inspected. No full instruction/MMU/FPU semantic comparison this pass. Ordinary-word hits do not implicate Previous. |
| i860Xp | All 111 tracked files scanned; core model and NOTICE inspected. `NOTICE:6–7` explicitly distinguishes rewrites from what is not established about the rest. Older I860 history must not automatically be treated as an audit of this exact XP revision. |
| DSP56003 | All 33 tracked files scanned; README and core header/state inspected. README's independent-origin assertion (`README.md:3`) is a project claim, not independent verification; its conformance caveat remains (`:5,30–34`). |

## Origin statements and packaging issues

The project itself does not support a blanket clean-room guarantee:

- `Documentation/PROVENANCE.md:9–16` says its CLEANROOM specifications describe
  existing code and that the device layer is not clean-room. Lines 22–35 record
  an older r1870 comparison and earlier shared device behavior. That is historical
  testimony, not proof that every old finding survives at today's pins.
- Current Board NeXTADB/NeXTDMA `NOTICE.md:3`, Chips Clock `NOTICE.md:3–5`, and Host
  EmulatorAudio `NOTICE.md:3` retain explicit non-clean-room qualifications.
- `NOTICE:10–11` still names I860, whereas the lockfile uses i860Xp
  (`Package.resolved:13–18`). `NOTICE:63` also cites an old pre-extraction source
  path. Documentation consistency should be corrected separately, without deleting
  truthful qualifications or required attribution.
- The bundle recipe copies processor notices/licenses from sibling repositories,
  not pinned checkouts (`Bundle/make-app.sh:37–41`). It does not explicitly collect
  the extracted MacXT package notices in that copy section. This is an engineering
  packaging review item, not a legal conclusion about licensing compliance.

### Outside SwiftPM: nextufs

`Bundle/build-first-aid.sh:5–23` pins and builds the separate nextufs helper at
`1ccaa87c6f9e3c601f364ff108c0b319dc168017`; `Bundle/make-app.sh:31–32` bundles it and
its license. The cached source's `LICENSE:1–21` is MIT. An additional scan of 183
cached files (excluding the build directory) found no exact whole-file matches
with the Previous export; 20 word hits concern prior values/test targets, not an
identified emulator reference. This helper scan is separate from the 1,139-file
tracked inventory and did not include the six-line detector or full semantics.
The cached source was not freshly re-extracted or verified against the pinned
archive during this audit.

### Assets and local-only data

The 41 tracked binaries include `Guest/MacXTTools.img`, icons/screenshots, two
WindowShade sound files, and 21 site SQLite/state files. No binary was identical
to a file in the Previous source export. That is **not** an asset provenance audit:
the guest image was not unpacked, database content was not reviewed, sounds were
not played or transcribed, and screenshot origins were not established. The bundle
explicitly includes the guest image (`Bundle/make-app.sh:35–36`). Ignored local
ROM/OS images, build products, and Git history are outside this audit. Root legacy
package copies, guest sources, scripts, site text and tests were text-scanned, not
all manually compared function by function.

## Next work and verification limits

1. Preserve accepted Caps Lock and shared hardware/protocol formats.
2. Prioritize palette, SCSI change attention, and floppy result/underrun policies
   for focused three-way tests before any production substitution.
3. Finish deeper processor, networking, browser/guest-patch, helper and asset
   reviews if the goal is a publication decision rather than a behavior inventory.
4. Review the bundle's actual notices and data contents before distributing it.

No functional tests, guest boots, UI runs, or package rebuilds were used to establish
these findings. A documentation-only Release build, if run to check the report
commit, is not additional compatibility evidence. Prior passing tests and existing
KMS/turbo failures are historical results, not rerun results from this audit.
MacXT and MacXTCore were verified private at the start and no visibility operations
were performed. This report is not permission or certification to publish either.
