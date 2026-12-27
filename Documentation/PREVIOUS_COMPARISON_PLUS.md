# MacXTPlus: Previous / pre2 comparison

## Scope and decision rule

This is a bounded source comparison of the eleven Plus modules, followed by three
applicable fixes and serial tests. It is not an exhaustive behavioral-equivalence
proof, a guest-boot certification, or independently verified clean-room history.
Existing attribution and licenses are retained. MacXTMachine was excluded.

Reference roots used during this review:

- `PLUS`: `Packages/MacXTPlus`; module paths below are relative to this root.
- `PREV`: `/tmp/prev-cmp/previous-trunk/src`.
- `PRE2`: `/Users/toddbruss/Documents/GitHub/MacXT_pre2/Sources`.
- `CORE`: `Packages/MacXTCore/Sources/MacXTCore`.

Compare current behavior with Previous first. Where they match, check pre2;
retain agreement and prefer applicable pre2 differences, without substituting
incompatible protocols or rewriting equivalent code for appearance.
The earlier independence work alone did not satisfy this comparison.

## Changes applied

### SharedFolder — mount export alias

Previous registers mount procedures 1, 3 and 5, with procedure 0 inherited;
unregistered procedure 6 falls through to NOTIMPL (`PREV/slirp/nfs/MountProg.cpp:22–27`,
`PREV/slirp/nfs/RPCProg.cpp:10–13,31–40,78–79`). Before this change, current also
rejected 6. Pre2 accepts both 5 and 6 (`PRE2/NeXTNetwork/FileServer.swift:133–153`).
Current now accepts both, retaining the same export and missing-folder response
(`SharedFolder/Sources/SharedFolder/FileProtocol.swift:28–43`).
Regression coverage checks both aliases, the empty list and rejection of 7
(`SharedFolder/Tests/SharedFolderTests/MountCompatibilityTests.swift:5–18`).

Other observed boundaries were retained:

- Previous registers NFS at its fixed port but mount without an explicit port
  (`PREV/slirp/nfs/nfsd.cpp:101–105`). Current mount port 635 versus pre2's 713
  is therefore not an established current/Previous match requiring replacement
  (current boundary recorded in `Documentation/PLUS_INDEPENDENCE.md:57–63`;
  `PRE2/NeXTNetwork/FileServer.swift:21–30`).
- Current includes WRITE in its changing-procedure set
  (`SharedFolder/Sources/SharedFolder/FileProtocol.swift:16–17`); pre2's duplicate
  reply list excludes it (`PRE2/NeXTNetwork/FileServer.swift:109–131`). No equivalent
  Previous duplicate-reply policy was established. No cache-policy change was made.
- Current handles use volume, file number and birth information, and names use
  NeXTSTEP encoding with hexadecimal escapes
  (`SharedFolder/Sources/SharedFolder/FileProtocol.swift:143–153`,
  `SharedFolder/Sources/SharedFolder/GuestName.swift:11–33`). Previous's table maps
  virtual handles to canonical paths (`PREV/slirp/nfs/FileTableNFSD.cpp:38–51`).
  This is not a claim that the handle or filename implementations are equivalent.

### NVStore — reject a zero computed checksum

Previous computes the complement of the first fifteen end-around-carry words,
but its non-forcing branch only logs the comparison; it does not implement this
module's validation gate (`PREV/rtcnvram.c:1076–1097`). Thus the shared checksum
arithmetic is not evidence of identical validation behavior. Pre2 explicitly
requires the computed checksum to be nonzero and equal the stored word
(`PRE2/NeXTHardware/Devices/ParameterMemory.swift:68–80`).
Current now uses that predicate (`NVStore/Sources/NVStore/NVStore.swift:29–36`).
The regression checks zero-computed cases with stored 0000 and FFFF, load rejection,
a valid nonzero checksum and zero data with checksum FFFF
(`NVStore/Tests/NVStoreTests/ChecksumCompatibilityTests.swift:5–19`).

### PVBlock — reject a FIFO without blocking on open

Previous's image-file path uses blocking `fopen` (`PREV/file.c:381`). Current's
image open also lacked a nonblocking flag before this change. Pre2 uses
`O_NONBLOCK` before validating regular-file type
(`PRE2/NeXTHardware/Devices/SCSITarget.swift:84–91`). Current now does likewise,
retaining `O_NOFOLLOW`, `O_CLOEXEC`, sector-size validation and advisory locking
(`PVBlock/Sources/PVBlock/ImageFile.swift:13–25`).
The regression opens a named pipe without a writer and requires prompt rejection;
a bounded rescue path prevents an old implementation from stranding its worker
(`PVBlock/Tests/PVBlockTests/ImageOpenCompatibilityTests.swift:6–28`).

The PV register ABI itself is not Previous's SCSI interface. The inventory found
no matching ABI in the bounded reference searches. Current keeps whole-transfer
range checks, partial-I/O accounting and real flushes rather than replacing them
with the different SCSI paths (`PVBlock/Sources/PVBlock/PVBlockDevice.swift:99–121,143–144`,
`PVBlock/Sources/PVBlock/ImageFile.swift:30–48`;
`PREV/scsi.c:490–522,571–588`;
`PRE2/NeXTHardware/Devices/SCSITarget.swift:237–253`).

## Remaining eight modules — retained

The representative inventory below records the inspected boundaries, not every
function. Detailed read-only findings were returned in the local review records
`.agent/subagents/C4CA1E92.md:17–154` and `.agent/subagents/FA47BDFD.md:10–85`.

| Module | Previous first, then pre2 | Disposition and source evidence |
| --- | --- | --- |
| GuestPatches | No corresponding patch mechanisms found by the inventory's bounded keyword searches. Both reference displays use 1120×832, unlike the current HD extension. | Retain extensions; no replacement inferred from absence of search hits. Current `GuestPatches/Sources/GuestPatches/HDScreen.swift:227–243,267–288`; `PREV/gui-sdl/sdlscreen.c:26–27`; `PRE2/NeXTHardware/DisplayFrame.swift:73–74`. Patch execution was not exercised in a guest. |
| N11Clock | Current XP label differs from Previous's XR label and agrees with pre2's XP selection. Scheduling is outside this Plus label module. | Retain. `N11Clock/Sources/N11Clock/N11Clock.swift:2–7`; `PREV/configuration.c:1131`; `PRE2/NeXTHardware/Devices/NeXTdimensionBoard.swift:24–27,310–311`; integration in `CORE/N11ClockIntegration.swift:7–10`. |
| StartupDisk | The sd/fd boot letters agree across current, Previous and pre2. Other boot choices and SCSI target setup are not interchangeable implementations. | Retain. `StartupDisk/Sources/StartupDisk/StartupDisk.swift:51–57`; `PREV/rtcnvram.c:966–985`; `PRE2/MacXT2/SettingsWindow.swift:78–81`. No Machine or SCSI changes. |
| LANBridge | Guest-unicast plus group-address filtering matches Previous. The inventory found no pre2 BPF bridge counterpart; pre2 uses a socket-based virtual gateway. | Retain filter and existing setup/queue behavior. `LANBridge/Sources/LANBridge/PacketFilter.swift:12–24,41–67`; `PREV/enet_pcap.c:146–177`; `PRE2/NeXTNetwork/VirtualNetwork.swift:1–3`. No live wired-bridge validation. |
| GuestBrowserHost | No browser service counterpart found in the bounded Previous/pre2 searches. Current is a private guest protocol with acknowledgement-paced updates. | Retain. `GuestBrowserHost/Sources/GuestBrowserHost/WebBrowserService.swift:8–16,55–80`, `WebBrowserSession.swift:84–87,303–305`. Only WebHostServer, WebBrowserService, WebBrowserSession and WebFrameEncoder were read for this comparison, not the WebPage*, PagePane, PagePixels or RunLength implementations. |
| PostScriptPrinting | Previous and pre2 expose hardware/raster printers, not the current network PostScript job protocol. Output-to-folder similarity does not make these interchangeable. | Retain LPD/raw services. `PostScriptPrinting/Sources/PostScriptPrinting/PrintServices.swift:16–17,84–85`, `LineDaemonDialogue.swift:141–168`; `PREV/printer.c:37–66,589–602`; `PRE2/NeXTHardware/Devices/LaserPrinter.swift:29–64`. |
| SharedClipboard | No Previous clipboard service found. Current and pre2 share T/R/I forms and NeXTSTEP text encoding, but pre2 uses rsh/514 and decimal lengths rather than persistent 3336 and binary framing. | Retain compatible current guest protocol and acknowledgements. `SharedClipboard/Sources/SharedClipboard/ClipboardContents.swift:16–41`, `GuestClipboard.swift:1–19,53–73`; `PRE2/NeXTNetwork/ClipboardServer.swift:36–49,112–117,129–131,215–230`. No rsh substitution. |
| SystemInfoHost | No guest report-service counterpart found. Previous's host CPU-count helper serves configuration, not the guest service. | Retain 3334 report and 3335 TIME/COPY protocol. `SystemInfoHost/Sources/SystemInfoHost/SystemInfoServices.swift:10–66`; `PREV/gui-sdl/sdlhost.c:116–117`, `PREV/configuration.c:549,607`. No pre2 replacement identified. |

## Verification

Implementation and three regression tests are committed in `e535cbe`.
Runs were serial. Actual process executable names were checked before each suite;
other sessions' tests were not interrupted. Pre-change failing runs were not
executed because the lane was occupied; no red-before-green claim is made.

| Check | Observed result | Local log |
| --- | --- | --- |
| Plus builds including test targets | Passed | `/tmp/macxt-plus-review-build.log`, `/tmp/macxt-plus-nvram-build.log`, `/tmp/macxt-plus-fifo-build.log` |
| `swift test --package-path Packages/MacXTPlus` | Exit 0; 124 reported tests across targets, 9 opt-in skips | `/tmp/macxt-plus-comparison-tests.log` |
| `swift test --package-path Packages/MacXTCore` | Exit 0; 14 tests passed | `/tmp/macxt-plus-comparison-core.log` |
| Root `swift test` | Exit 0; 500 tests in 14 suites passed, 51.448 seconds | `/tmp/macxt-plus-comparison-root.log` |
| Plus `show-dependencies` | No external dependencies found | Manifest also has `dependencies: []` at `Packages/MacXTPlus/Package.swift:21` |
| `git diff --exit-code 05c2e68 -- Packages/MacXTMachine` | Empty, exit 0 | Machine unchanged from independence baseline |
| `git diff --check` | Exit 0 | No whitespace errors |

The nine skips are eight opt-in benchmarks and the live bridged-ARP test. Passing
unit/integration suites does not establish exhaustive Previous parity. No guest
boot, live BPF traffic, universal Release build, or app launch was performed for
this comparison. Previous searches covered its 412-file src tree, not its entire
repository; absence means no counterpart found within those searches. The pre2
host-service search covered Sources, not all tools or guest programs.

The inventory also reported stale N11Clock/LANBridge specification text and an
unreproduced SSD symlink preflight/open discrepancy. Those were not treated as
applicable Previous-match fixes and were not changed in this review
(`.agent/subagents/C4CA1E92.md:101,125–129`, `.agent/subagents/318D40CA.md:3`).
