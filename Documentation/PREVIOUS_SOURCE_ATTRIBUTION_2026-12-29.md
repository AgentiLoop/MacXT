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
committed by `andreas-g1` at 2026-12-29T16:39:47.824872Z. The SourceForge HEAD
browser independently displayed r1901. This is the latest observed revision at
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
No dependency pins were advanced by this attribution task. Comments in sibling
repositories therefore do not alter the source snapshot selected by MacXT's
existing lockfile. The retained Machine copy is not its remote dependency.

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

- Historical MacXT `Sources/MacXT/TMC.swift:15` contains `0x0D17038F`, also
  present in Previous r1901 `src/tmc.c:498`. Current remote MacXTBoard
  `NeXTTurboMemoryController/Sources/NeXTTurboMemoryController/TMC.swift:14,85-86`
  initializes/resets control to zero. No comment was added to the divergent local
  Board branch: local HEAD `5b3b5cbe3961e1df9f5835dc4a1f91de87ca5c4b` differs from
  remote main. Branch reconciliation was not authorized by this attribution task.
- Historical MacXT `Sources/MacXT/KMS.swift:197-199` contains the keyboard magic
  mask and reset/NMI words also present in Previous r1901 `src/kms.c:192-197`.
  Current remote MacXTBoard `NeXTKMS/Sources/NeXTKMS/KMS.swift:214` dispatches a
  `.reset` command. The command decoder was not traced in this pass; no claim of
  current derivation or removal of every related value is made.
- MacXTDimension `NeXTdimension/Sources/NeXTdimension/Dimension.swift:54-75`
  and Previous r1901 `src/dimension/dimension.cpp:42-53` were compared for board
  storage; Previous `src/dimension/nd_mem.cpp:17-32` was also read. Shared memory
  capacities are not enough to establish copying. The current header's
  measurement claims (`Dimension.swift:1-9`) were not independently reproduced.
  No new per-file author or derivation claim was added.

## Unfinished scope

This pass does not exhaustively review DMA, KMS, TMC, RTC, Ethernet, SCSI, optical
storage, audio, DSP56003, M68K, host integration, services, every i860 instruction,
or every NeXTdimension register. It is not an automated whole-tree similarity
scan or a semantic equivalence audit. The older audits contain leads, not proof
that every historical observation still applies. Unedited areas are **not**
certified independent. No legal conclusion or complete attribution-coverage
claim is made.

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
