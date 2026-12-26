# MacXTBoard against Previous

Compared on 26 December 2026: `Packages/MacXTBoard` at `8972b25` with Previous (github.com/itomato/previous,
`9776538`, GPL). The question: what matches Previous and has no source that is not GPL? Sources taken: makers'
manuals, NeXT's own ROMs, kernel and brochures, NetBSD (BSD licence), magazines and papers. MacXT2 is the same
author's and is named as such; it is not counted as an outside source. Where a rule has
no source and MacXT2 differs and works, MacXT2's is used: the aim is original code, not a match.

## Text

50 Swift files (tests included) against 463 of Previous's, ignoring case. Shared: no string but the machine's
name "NeXTstation"; two runs of twelve code tokens, both the list "1, 2, 3, ..." in a test; one run of six
comment words ("in image 2, X and Y"), in a test. Renamed or restructured code would not be found this way.

## Changed

| Rule | Previous | Why | Now |
| --- | --- | --- | --- |
| The serial controller's block answered again every 512 bytes, and its clock byte at four addresses | `ioMemTabNEXT.c:290-295` | NetBSD's `cpu.h` and `zs.c`, NeXT's ROMs and kernel have five bytes, once | $02018000-$02018004 (`NeXTSerial` 3.1) |
| Video memory repeated through 16 MB on three boards | `cpu/memory.c:1138-1148` | No source. NetBSD's `cpu.h` gives one stretch for each board | Once, on every board (`NeXTBoardFacts`) |
| The optical drive's average seek, about 88 ms with "no figure held" | `mo.c:1312-1320` (its own formula) | 96 ms: BYTE, November 1988; ACM, doi 10.1145/74657.74659 | 96 ms (`NeXTOpticalController` 3.5) |

With the first two changes and without them (MacXT 0.1.25), NEXTSTEP 3.3 and OPENSTEP 4.2 draw the same
picture at the desktop on the four boards, and on screens of 1920 x 1080 and 2048 x 1280.

## Matching, and now with a source beside it

| Rule | Source |
| --- | --- |
| Turbo memory controller: NMI register at $02200020 | NEXTSTEP 3.3 kernel `_adb_force_NMI`, `_nmi`; ROM Rev 3.3 $01009FFC, $0100C5C6 |
| The same: screen size in the low twelve bits of $88 and $8C, $118 and $340 | ROM $0100039A, $0100C68A; kernel $04097F02. **Our specification said that nothing writes them; the ROM does** |
| The same: 5 takes the retrace interrupt back, 6 lets it come | ROM $010067EA; kernel $04097C92 |
| Serial ports: order, clock byte, interrupt bit | NetBSD `cpu.h`, `zs.c` |
| Video memory's addresses and row distance | NetBSD `cpu.h`, `nextdisplay.c` |
| DMA fault: BUSEXC with COMPLETE, ENABLE clear | NetBSD `nextdmareg.h` (NeXT's `dma.h`); kernel `_dma_intr` |
| An empty memory bank reads as its address | ROM Rev 2.5 $010042EA compares each long with its own address |
| Optical disk at 3000 rpm | NeXT's brochure, "What the future has in storage" |
| The optical drive's two further status words are 0 | kernel `_od_fsm`: it asks for $2800 only if bit 0 of the first word is set and for $2A00 only if bit 0 of the second is, and looks up the other bits in its table of errors ($040B27EC: "focus failed", "laser power failed"). 0 is no error |
| De-emphasis of 50 and 15 microseconds | the CD standard's curve. That NeXT's sound box has it is still assumed |

The rest of what matches (registers, bits and interrupts of the DMA chip, timer, keyboard and sound interface,
printer, ADB, NextBus chip and DSP port) has its source in each module's `CLEANROOM_SPEC.md`.

## Matched with no source: now MacXT's own rules

Six rules matched Previous and had no source. MacXT2 (folder `MacXT_pre2`, `c31a12b`) is the same author's own
code. It works, and has a different rule for five of them; those were taken from it on 26 December 2026. Neither
rule has a source outside, so all stay marked assumed. Beside each is what NeXT's own code shows: the ROMs
Rev 2.5 v66 and Rev 3.3 v74, NEXTSTEP 3.3's kernel (`/sdmach`) and its audio driver (`audio_reloc`).

| Rule | Where | Before | Now, as MacXT2 | NeXT's code |
| --- | --- | --- | --- | --- |
| A timer count of 0 | `NeXTHardclock` 3.2 | did not count | 65,536 microseconds | `__set_timer` never sets less than 500 |
| The revision the sound box of a turbo board gives | `NeXTKMS` 4.6 | 1 | 0, as on every board | `_snd_device_vol_set` sends the volume by $C2 if it is not 0 and through the pins of $C4 if it is; `_evsioctl` also passes the number on to programs |
| Whom the monitor asks after a reset | `NeXTKMS` 3.1, 3.3 | the keyboard | no device, until a list is sent | both ROMs ($0100831A, $01009942) and the kernel ($0407CF62) send the list while they set up the keyboard |
| A frame sent by command $C7 | `NeXTKMS` 3.2 | heard only while sound out runs, repeated as its mode says | heard once, always | the ROMs send it after starting sound out ($01004146; $01005930, $01005958), the driver on an underrun ($36C4) |
| The sound box after a reset | `NeXTKMS` 3.1 | kept its volume and switches | full volume, speaker on, filter out | `_snd_device_init` sets the volume from the clock chip's RAM, whatever it was |

The sixth is the same in MacXT2, so there was nothing to take: a reset leaves the DMA chip's address registers
(`NeXTDMA`). A real board would settle it.

## Not covered

Previous's `tmc.c` (to line 330), `sysReg.c` (to line 330), its register tables, video memory and DMA fault
paths were read for this. For the other files the list came from the reading of 24 December 2026
(`PROVENANCE_REVIEW_2026-12-24.md`), checked against today's code. The other packages were not compared.
