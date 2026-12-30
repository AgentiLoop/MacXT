# Previous source attribution — verified, bounded review (2026-12-29)

## Status and accuracy boundary

This is a **partial source-attribution audit**, not a certification that every
Previous-derived passage has been found. Each credit below is limited to the
primary evidence inspected. Similar hardware behavior, constants alone, negative
text searches, and successful builds do not establish authorship or independent
origin. The historical reviews remain historical; their conclusions are not
silently promoted to conclusions about today's entire codebase.

No runtime behavior, copyright ownership, or license terms were changed. Source
comments distinguish historical origin, current implementation, project authors,
and specifically named upstream component authors.

## Exact snapshots

Previous trunk HEAD was queried through `svn info --xml` on 2026-12-29 at
22:15 UTC, then exported with `svn export -r 1901`. The server reported r1901,
committed by `andreas-g1` at 2026-12-29T16:39:47.824872Z. This is the latest observed revision at
that check, not a promise about later upstream updates.

Upstream repository: `https://svn.code.sf.net/p/previous/code/trunk`.
Immutable source URL pattern:
`https://svn.code.sf.net/p/previous/code/!svn/bc/1901/trunk/<path>`.
The temporary inspection export is `/tmp/macxt-previous-r1901`; it is not needed
when reproducing the inspection from the pinned repository revision.

| Repository | Pre-edit source revision inspected | Selection |
|---|---|---|
| MacXT | `a0fa01f503cd427695073bc20701151894c5d8c5` | Current checkout; retained Machine source and historical documents |
| MacXTChips | `9f67dbe979aed545b72bc3b1c4bc6112a1505b03` | Local HEAD, remote main, and MacXT lockfile agree |
| MacXTMachine | `46b211f808987ed53569350b4b88bb133884212d` | Local HEAD, remote main, and MacXT lockfile agree |
| i860Xp | `c9fe2a1a47b2b31046f1b4272cd25c6166dcf553` | Local HEAD and remote main agree |
| MacXTDimension | `89126cc910b5f6627b3ba047b397c9381b7a3200` | Local HEAD, remote main, and MacXT lockfile agree |
| MacXTBoard | `4455442c63a04528eebebd800ecf2ae0af9b6e2f` | Remote main and MacXT lockfile; inspected through `git show`, not divergent local HEAD |
| Historical MacXT | `4f9cee8702ba75a94de51affa0c036388e2b71b2` | Source read directly with `git show` |

MacXT pins i860Xp `bde1bb4319ad6b7426797573cda5495eb2b86a9f`, not the latest
source revision above. `git diff` between that pin and the reviewed HEAD showed
changes only in `LICENSE` and `NOTICE`; the reviewed processor code was unchanged.
The first pass advanced no dependency pins; they were advanced after the second
pass, as recorded there. The retained Machine copy is not its remote dependency.

## Author evidence and credit rules

- Previous r1901 `readme.previous.txt:588` names **Andreas Grabher, Simon
  Schubiger and Gilles Fétis** as the authors of Previous. These are project-level
  credits, not an assertion that each person wrote every device file.
- Previous r1901 `src/scc.c:1-10` and `src/floppy.c:1-9` identify Previous and
  GPL-2.0-or-later, but do not name an individual author in their headers. The
  new comments credit the project and contributors rather than inventing a
  per-file author.
- Previous r1901 `src/dimension/i860.cpp:7-14` explicitly names **Jason
  Eckhardt** for the original emulator and **Simon Schubiger** for the
  Previous/NeXTdimension changes. Its non-commercial/MAME-license wording and
  additional credit condition are retained in i860Xp `NOTICE:17-29`; this audit
  neither replaces those terms nor resolves compatibility with GPL.
- Previous r1901 `src/dsp/dsp_cpu.c:1-19` credits the **ARAnyM developer team**.
  That notice alone is not evidence that the current DSP56003 implementation
  derives from that file, so no new DSP source attribution was asserted here.

## Source comparisons and comments added

Line numbers in the comparison columns refer to the pre-edit revisions above.
The source comments are additive; existing hardware references are retained.

| Area | Historical evidence directly checked | Current source comparison | Credit location after edit |
|---|---|---|---|
| Serial controller | Historical MacXT `Sources/MacXT/SCC.swift:67-82` has the reset assignments/masks in the same sequence as Previous r1901 `src/scc.c:628-648`. This corroborates the historical derivation finding in `PROVENANCE_REVIEW_2026-12-24.md:54-84`. | MacXTChips `Serial/Sources/Z8530/SCC.swift:26-40` uses two Channel values and delegates resets, rather than retaining the historical register-array sequence. Its current register interface was also inspected (`:82-132`). | MacXTChips `Serial/Sources/Z8530/SCC.swift:1-10`; commit `187155a`. Credit explicitly describes historical origin, not unchanged code. |
| Floppy controller | Historical MacXT `Sources/MacXT/Floppy.swift:113-122` has 22000/11000/5500 microsecond sector times, the 1000 fallback and 200000 seek timing; compare Previous r1901 `src/floppy.c:321-331`. This corroborates the historical finding in `PROVENANCE_REVIEW_2026-12-24.md:86-104`. | Current MacXTChips `Floppy/Sources/Intel82077/Diskette.swift:55-70` divides a 200000-microsecond revolution by the disk's sector count, rather than retaining that table. | MacXTChips `Floppy/Sources/Intel82077/Floppy.swift:1-10`; commit `211ce35`. Credit records historical timing origin, not unchanged current timing. |
| Board registers | Historical MacXT `Sources/MacXT/BoardRegisters.swift:158-160` contains `0xC22E7600`; Previous r1901 `src/sysReg.c:589-591` defines that Turbo mask. The prior documented origin finding is `PROVENANCE_REVIEW_2026-12-24.md:86-104`. | Current MacXTMachine `Sources/MacXTMachine/BoardRegisters.swift:180-184` uses its current interrupt-priority implementation; the historical Turbo-mask declaration is absent from this file. The retained MacXT copy was also inspected. | MacXTMachine `Sources/MacXTMachine/BoardRegisters.swift:1-10`, commit `5a5cb7f`; MacXT retained `Packages/MacXTMachine/Sources/MacXTMachine/BoardRegisters.swift:1-10`, commit `56316ce`. Project authors are not presented as per-file authors. |
| i860 processor entry point | Previous r1901 `src/dimension/i860.cpp:7-14` provides explicit named credits; `readme.previous.txt:38-39` identifies its use of Eckhardt's emulator. i860Xp `NOTICE:11-29` already retains those credits and terms. | i860Xp `Sources/Core.swift:103-117` exposes register access through `r.peek`/`setR` and `f.peek`/`setFS`; Previous `src/dimension/i860.cpp:119-144` uses `m_iregs` and typed accesses into `m_fregs`. This limited interface comparison does **not** establish the origin of each Swift routine. | i860Xp `Sources/Core.swift:1-8`; commit `b95b2fa`. Credit says who wrote the upstream emulator and explicitly avoids a blanket copying claim. |

## Additional inspected evidence — not a completed attribution finding

- TMC and KMS, left open by the first pass, are credited in the second pass below.
- MacXTDimension `NeXTdimension/Sources/NeXTdimension/Dimension.swift:54-75`
  and Previous r1901 `src/dimension/dimension.cpp:42-53` were compared for board
  storage; Previous `src/dimension/nd_mem.cpp:17-32` was also read. Shared memory
  capacities are not enough to establish copying. The current header's
  measurement claims (`Dimension.swift:1-9`) were not independently reproduced.
  No new per-file author or derivation claim was added.

## Second pass

Method: every identifier containing an underscore in the Swift files of historical
MacXT `4f9cee8` was looked up in Previous r1901, and MacXT commit messages were
searched for statements about Previous. Line numbers were checked by script against
both trees before any comment was written. All paths under "Previous" are in `src/`.

| Area (credited file) | Evidence in MacXT history | Previous r1901 | Credit |
|---|---|---|---|
| Clock (`RTCSerial.swift`) | Comments name `RTC_Reset` and `Timing_SetUnixTimeStruct` (`RTCSerial.swift:70,215`) | `rtcnvram.c:827,144` | Project |
| ADB (`ADB.swift`) | Comment names `adb_check_interrupt` (`ADB.swift:55`) | `adb.c:245` | Project |
| Hardclock (`Hardclock.swift`) | Comment names `Hardclock_Interrupt_Handler` (`Hardclock.swift:75`) | `sysReg.c:623` | Project |
| DMA (`DMA.swift`) | Comments name `floppy_select` and `DMA_Reset` (`DMA.swift:158,557`); same receive steps (`:343-376`) | `dma.c:419,825-877`, `reset.c:69` | Project |
| TMC (`TMC.swift`) | Same control, timing and identity values (`TMC.swift:15-29`) | `tmc.c:58,206-213,498` | Project |
| KMS (`KMS.swift`) | Same key mask and reset/NMI words (`KMS.swift:197-199`) | `kms.c:193-197` | Project |
| Sound box (`SoundBox.swift`) | Same order of tests (`KMS.swift:245-267`) | `snd.c:250-274,293-309` | Project |
| RAMDAC (`Bt463.swift`) | Same ID and revision (`Bt463.swift:44-53`); commit `ee4b94a` | `ramdac.c:27-28` | Project |
| Optical check bytes (`OpticalBlockCode.swift`) | Same order of steps (`Optical.swift:352-374`); commit `09ae4f1` | `rs.c:339-378`; author at `:10` | Olivier Galibert |
| Shared folder (`FileTree.swift`) | Commit `1e6f3bf` | `slirp/rpc/vfs.c:323-335,378-381`; authors at `:4-5` | Simon Schubiger, Andreas Grabher |
| NetInfo (`NetInfo.swift`) | Same directory order (`NetInfo.swift:55-64`) | `slirp/rpc/netinfo.c:485-533`; authors at `:4-5` | Simon Schubiger, Andreas Grabher |
| DHCP (`GatewayServices.swift`) | Same option order (`UserNetwork.swift:393-397`); commit `b5331ce` | `slirp/bootp.c:233-268`; copyright at `:4` | Fabrice Bellard (QEMU) |
| Network plan (`UserNetwork.swift`) | Same addresses (`UserNetwork.swift:23-43`); commit `517d8b7`, which notes QEMU has the same plan | `slirp/ctl.h:2-22`, `slirp/slirp.c:17-18,660` | Project |

The same search strengthens two first-pass credits: comments in historical
`BoardRegisters.swift:239` and `Floppy.swift:142,182` name Previous's
`floppy_stat_read` and `floppy_start` (`floppy.c:893,169`).

Commits: MacXTChips `21099a9`, MacXTPlus `b7394e3`, MacXTServices `ce3a32c`, and
MacXTBoard `9a9bb6d` on branch `previous-credits`, made from `origin/main` because the
local `main` there has diverged. The copies of the three network files kept in this
repository carry the same credits. Release builds of these packages and of MacXT
passed; only comment lines were added.

The credits were then pushed to each package's `main` (MacXTBoard `6047554` contains
`previous-credits`), and the pins in MacXTDimension, MacXTBoard, MacXTMachine,
MacXTCore and MacXT were advanced to them. Between the old and new pins the Swift
sources, manifests aside, differ only by added comment lines. MacXT's Release test
run of 500 tests has four failing tests (nine issues), all of the keyboard and sound
interface; the same four fail with the same nine issues at the old pins.

## Unfinished scope

No origin evidence was established, and no credit was added, for the SCSI
controller and targets, Ethernet chip, optical controller and drive, printer,
NextBus interface chip, DSP board logic, DSP56003, M68K, host integration,
individual i860 routines or NeXTdimension registers. These were not
exhaustively compared. This is not an automated whole-tree similarity scan or a
semantic equivalence audit. The older audits contain leads, not proof
that every historical observation still applies. Unedited areas are **not**
certified independent. No legal conclusion or complete attribution-coverage
claim is made.
## Continuation checkpoint — additional historical credits

The audit remains **partial**. The continuation inventoried 772 tracked code,
test, tool and manifest files at MacXT `6cbb3ba` and its 11 pinned packages,
and ran candidate comparisons against the existing r1901 export. This was not
complete manual review. Temporary artifacts: `/tmp/macxt-attribution-20261229`.
Four guest `.iconheader` files and seven HTML files were additionally checked
for coverage gaps.

These additional historical-source comments were built in Release and committed
locally, without runtime changes. They supersede the corresponding outstanding
items in the preceding Unfinished scope section:

| Repository / file | Commit | Evidence (historical MacXT / Previous r1901) |
|---|---|---|
| MacXTBoard / Printer.swift | `20fee7a` | Printer.swift:50-108 / printer.c:149-155,195-263,670-734 |
| MacXTChips / Ethernet.swift | `98cfb8b` | Ethernet.swift:235-260 / ethernet.c:562-602 |
| MacXTChips / ESP.swift | `80a2934` | ESP.swift:291-305 / esp.c:503-519 |
| MacXTChips / SCSITarget.swift | `310a54c` | SCSITarget.swift:169-176,225-227 / scsi.c:355-410,189 |
| MacXTBoard / Optical.swift | `0339daf` | Optical.swift:183-188,201-211,249-256 / mo.c:833-845,910-927,982-998 |
| MacXTBoard / DSPBoard.swift | `22d3250` | DSPBoard.swift:174-204 / dsp/dsp.c:139-170 |
| MacXTDimension / Dimension.swift | `a19e2bf` | Dimension.swift:407-408,439,452 / dimension/nd_devs.cpp:263-271,363-374,441-444,490-497 |
| MacXTMachine / BusMemory.swift | `739ab25` | NeXTBus.swift:417-434,456 / cpu/memory.c:560-586,632-651 |
| MacXT / retained Machine BusMemory.swift | `e8d9763` | Same historical memory-write credit |

Historical Swift paths are under `4f9cee8:Sources/MacXT/`; Previous paths are
under r1901 `src/`. Comments distinguish historical models from replacements.
At this checkpoint no package pins had been advanced and the commits had not
been pushed. They were subsequently pushed to each repository's main branch.
The retained Machine package built separately; no full root regression run or
emulator boot was performed during that checkpoint.

### Release integration — 0.1.30

The release usage credits are consolidated in root `NOTICE`, including Previous's
project authors, Jason Eckhardt and Simon Schubiger for i860, Olivier Galibert,
and the shared-folder, NetInfo and QEMU DHCP author credits already evidenced above.
All eleven resolved dependencies were checked against their published main tips,
including every nested revision constraint. The newer printer, Ethernet, SCSI,
optical, DSP-board, NeXTdimension and memory-write credits are now included in
the resolved source graph, rather than merely linked as excluded future changes.
Release builds passed for the updated Board, Dimension, Machine, Core and root.
`Package.resolved` is the authoritative exact revision list.

Packaging now copies license and notice files from those resolved checkouts,
verifies their HEAD against the lockfile, and includes the lockfile plus links to
all exact package revisions in the app. This completes the release usage-credit
integration, not the full per-file provenance audit listed below.

Remaining work:

- Preserve the frozen manifest/scanner and meaningful per-file outcomes in the
  repository. Automated-only coverage must not be called manual review.
- Finish processor, network, browser/guest, test and helper review. CPU-board
  NBIC and later optical-drive provenance remain unresolved.
- Verify the M68K historical MAME `test_condition` reference in `34beb05` and
  comment-only replacement in `6cf38e8`; do not infer Previous origin from the
  shared predicate equations or change licensing without evidence.
- Extend historical turbo/reserved-floppy register, optical DMA and Dimension
  scheduling credits where justified.
- Correct SharedFolder's historical comparison: MacXT folded inode bits by 31
  versus Previous's 32 and restored permissions at a different time. Review the
  removed `$FFFF` mode sentinel recorded by MacXT `1e6f3bf`.
- Review inconsistent module NOTICE license descriptions; no legal compatibility
  conclusion has been made.
- Reconcile the historical failed-test paragraph above with the later restored
  Board rules and perform final validation before declaring completion.



## Reproduction and upstream file fingerprints

Check the repository revision with `svn info --xml` and export exactly r1901.
Use `git show <revision>:<path>` for the MacXT snapshots in the tables. The
following SHA-256 hashes pin the upstream files actually used as primary evidence:

| Previous r1901 file | SHA-256 |
|---|---|
| `readme.previous.txt` | `260ad8a8f26ad0ece40efbcc4c65d55a958908f3274aa89bcf4e1d78c12facce` |
| `src/scc.c` | `6394dbbfcbfa2d012780889adbe9f4adf7f38c1ed11e9388b47d785f45e16b63` |
| `src/floppy.c` | `ce8522ffe93af18ea779f27773392c2dec363ba78acbf4c832c4c3c0abf75161` |
| `src/sysReg.c` | `513475a8ee9bd878e9010359aad15f39a470bb1eb1f451c8007b1e9c6b432550` |
| `src/tmc.c` | `16c39a744b403d803d78d6020121b10ab1cd0ff57a681fa589679c9dcdc7ba9d` |
| `src/kms.c` | `d1f440cc277322cb4f27812336f8c10d7c2fa7cf7a0a4cc093fef6245bed7b64` |
| `src/dimension/i860.cpp` | `31cb9bf7412721fef731fff15e8bef5316e2ffac6b79f314f347616d19ac6d90` |
| `src/dimension/dimension.cpp` | `162cfc41db5680b08bc750765e7b6548c1d1ccea2dd58a315c5d9e228b9097de` |
| `src/dimension/nd_mem.cpp` | `2ba7aa9b181f848b4ef121ec6ee6bd3ba8ba91dc1f8be2c5826dadb828373f8c` |
| `src/dsp/dsp_cpu.c` | `4de8b88d2348282499e672708efc9cf7bd3115123d4d6c71c634ddb6200d4cf8` |

## Validation

Release builds passed after the respective source-comment edits for MacXTChips
(serial and floppy separately), i860Xp, MacXTMachine, and the retained Machine
package. The root MacXT Release build also passed against its unchanged pins.
i860Xp emitted existing `@usableFromInline`/`@inlinable` warnings.
A byte-for-byte check removed only each newly added comment prefix and compared
all five edited source files with their recorded baseline revisions: all original
bytes were unchanged. `git diff --check` passed in the four changed repositories.
These checks validate the edits and compilation, not historical authorship.
No emulator boot or full regression suite was run for these comment-only changes.
