# MacXTHost extraction comparison

## Current disposition

The user directed this comparison to focus on current behavior: when MacXT matches
Previous, compare MacXT_pre2; leave behavior alone when pre2 also matches, otherwise
use applicable pre2 behavior and test the change. Historical hash/origin questions
are not publication blockers. Existing licenses, notices and qualifications remain.
This is not an originality or clean-room certification.

Comparison started at MacXT `59a8488`, pre2 `c31a12b85dff24fa62e060590020d7450330c795`.
The local comparison tree is `/tmp/prev-cmp/previous-trunk/src`; its revision was not
independently verified. Citations below use pre-extraction paths at these revisions
unless a subsequent fix is explicitly identified. After extraction, replace
`Packages/MacXTHost/` with `../MacXTHost/` to locate the corresponding module.

## Audio — retain current behavior

The retained review is `.agent/subagents/0032D13D.md`.
- The mu-law expression in `Packages/MacXTHost/EmulatorAudio/Sources/EmulatorAudio/SoundSource.swift:23–27`
  matches `../MacXT_pre2/Sources/NeXTHardware/Devices/SoundInterface.swift:193–199`.
  Leave it alone under the user's rule.
- Current playback queues (`SampleRing.swift:32–41`, `SoundBuffer.swift:9,24,57`
  in the same source directory) already differ from the comparison tree's
  `gui-sdl/sdlaudio.c:51–76`, `snd.c:468–475`, and pre2's
  `Sources/MacXT2/HostAudio.swift:14–22,54–81`. No cosmetic rewrite.
- The reviewer found no ATC counterpart in either reference. Retain the current
  implementation and its qualifications; historical origin investigation is not
  part of this extraction. Old JSON hash records are historical, not a current
  inventory or proof of origin.

## Display and GuestScreen — retain current behavior

Reproduced read-only review: `.agent/subagents/5C484B21.md`. Prefixes below:
ED = `Packages/MacXTHost/EmulatorDisplay/Sources/EmulatorDisplay`;
GS = `Packages/MacXTHost/GuestScreen`; P2 = `../MacXT_pre2/Sources`;
Prev = `/tmp/prev-cmp/previous-trunk/src`.

| Behavior | Current | Prev | P2 |
| --- | --- | --- | --- |
| 1120 × 832 | GS/Sources/GuestScreen/ScreenSize.swift:13 | gui-sdl/sdlscreen.c:26–27 | NeXTHardware/DisplayFrame.swift:73–74 |
| High-pair-first 2-bit grayscale | ED/MetalDisplay.swift:50–53 | gui-sdl/sdlscreen.c:69–72,613–618 | NeXTHardware/DisplayFrame.swift:90–100 |
| RGB444 nibbles ×17 | ED/MetalDisplay.swift:54–57 | gui-sdl/sdlscreen.c:74–79 | NeXTHardware/DisplayFrame.swift:117–124 |
| Skip row padding | ED/PictureMemory.swift:25–30,83–87; Packages/MacXTCore/Sources/MacXTCore/MetalDisplay.swift:96–100 | gui-sdl/sdlscreen.c:93–101,118–125 | NeXTHardware/DisplayFrame.swift:89,112 |

These matches remain unchanged. Current shared Metal buffers/shader conversion
(ED/PictureMemory.swift:43–94, ED/MetalDisplay.swift:35–64) already differ from SDL
CPU conversion (Prev/gui-sdl/sdlscreen.c:84–128) and pre2 CGImage conversion
(P2/NeXTHardware/DisplayFrame.swift:84–129, P2/MacXT2/ScreenPicture.swift:7–18).
The current frame gate/watchdogs and larger screen sizes are not replaced merely
to resemble pre2 (ED/FrameGate.swift:53–81, ED/DisplayWatchdog.swift:15–60,
GS/Sources/GuestScreen/ScreenSize.swift:6–7,14–18).

### Consumer follow-up outside this extraction

The reviewer found that NeXTdimension palette application is absent from the
current consumer path, as in the comparison emulator, whereas pre2 maps channels
through the palette. Evidence: `../MacXTDimension/NeXTdimension/Sources/NeXTdimension/Dimension.swift:63,104,221`,
`Packages/MacXTCore/Sources/MacXTCore/EmulatorSession.swift:1079`,
`Packages/MacXTCore/Sources/MacXTCore/MetalDisplay.swift:103–106`,
Prev/gui-sdl/sdlscreen.c:133–151, and
P2/NeXTHardware/DisplayFrame.swift:139–152. This needs a separate cross-package
behavior change and palette-only redraw tests; it is not a defect in the Host
module's raw rgbx input contract. No palette change is included here.

The review also identified stale API inventories/line counts in module specs.
They remain qualified as historical documentation, not current API inventories.

## Media — one supported fix

Retained reviews: `.agent/subagents/62CA96AA.md` and `.agent/subagents/7938B040.md`.

- **FIFO/type handling:** original `Packages/MacXTHost/EmulatorMedia/Sources/EmulatorMedia/FileStore.swift:60–82`
  opened with blocking flags before type inspection. The comparison tree uses
  plain fopen (`file.c:681–719`, `scsi.c:1100–1107`). Pre2 uses O_NONBLOCK and
  rejects nonregular files (`../MacXT_pre2/Sources/NeXTHardware/Devices/SCSITarget.swift:84–90`,
  `FloppyDiskImage.swift:26–32`, `OpticalDiskImage.swift:22–30`). A bounded local
  subprocess reproduced the read-only FIFO open waiting without a writer.
  Commit `823446e` adopts nonblocking open/type rejection while retaining MacXT's
  intentional character/block-device support. It clears O_NONBLOCK before
  supported I/O. Commit `0081a69` adds two regression tests for FIFO/directory
  rejection, regular-file flags and empty-device handling. Both passed in 0.001 s;
  build and test-build passed. Log: `/tmp/macxthost-openedfile-tests.log`.
- **16 vs 24 boot filename bytes:** no functional repair bug demonstrated.
  The header field is 24 bytes (`../MacXT_pre2/Reference/NeXTSTEP33Developer/Headers/bsd/sys/disktab.h:36,70`;
  comparison tree `ditool/im.h:69–70`). The scoped CD repair writes a NUL-terminated
  `sdmach`, preserves the remaining bytes and recomputes the checksum
  (`DiskImageTools.swift:43–49,65–80` in the current media source directory).
  Existing scope/tests require the 16-byte edit (`EmulatorMedia/CLEANROOM_II.md:224,234,241`,
  `EmulatorMedia/Tests/EmulatorMediaTests/DiskImageToolsTests.swift:76–80`).
  Neither reference supplies an equivalent conflicting CD repair. Leave unchanged.

## Earlier documentation corrections and verification limits

- `913ad25`: older root README performance reports labeled historical.
- `7c1a3a4`: GuestScreen notice distinguishes its original move from added sizes.
- `d72fcbe`: media spec now describes attempted fsync on writable file release,
  not guaranteed per-write durability.
- Initial Host baseline: 74 reported tests, four optional skips, log
  `/tmp/macxthost-extraction-baseline.log`.
- No physical optical-media, live audio-device, or guest-boot validation performed
  in this extraction. Optional fixture/device checks must not be represented as run.

The current Host comparison is complete for extraction. No historical origin
research remains as a gate. Standalone tests, export name/license checks,
publication, external-only linkage and root integration verification follow.
