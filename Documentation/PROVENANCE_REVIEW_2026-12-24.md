# MacXT against Previous: code review of 24 December 2026

Read-only review. Nothing in the MacXT, M68K, i860Xp or DSP56003 repositories was changed, built or run.
This is an engineering comparison, not legal advice.

## Answer

**The code as it stands today is written by MacXT, not copied or translated from Previous. But the device
layer did originate from Previous, and a residue of Previous's own choices is still in it.**

1. **Origin.** The first version of MacXT in git (`4f9cee8`, 10 December 2026) was derived from Previous in
   its device layer. Its serial-chip file follows Previous's `scc.c` statement for statement, and five other
   files carry values that Previous's author made up (section 2). No file in that version names Previous, and
   it holds none of Previous's comments or messages.
2. **Today** (`7db5dee`, 24 December 2026). Those passages and values are gone. Automated comparison finds no
   Previous text, no translated routine and no Previous identifier in MacXT (section 3). A side-by-side reading
   of 25 module pairs found no routine that reads as a translation (section 4).
3. **What remains.** The same reading lists 88 choices that MacXT shares with Previous and that the hardware
   does not obviously dictate, and 12 short routines with the same order of steps. Most are marked weak or
   unsure. A dozen are specific enough to count as traces of Previous (section 5).
4. **The processor cores** (M68K, i860Xp, DSP56003) were compared by program only. That found nothing copied.
   Their origin cannot be checked from their git histories (section 6).

MacXT's own `Documentation/PROVENANCE.md` already says most of this: it calls "not a clean-room
implementation" "the accurate statement for the device layer" (lines 13-14) and says much of the logic and
"many values that no manual gives" were the same as Previous's (lines 27-28). This review confirms that from
the code, and adds the list in section 5.

## 1. What was compared, and how

| | Files | Lines |
|---|---|---|
| MacXT `7db5dee` with M68K `e7c806b`, i860Xp `94932e3`, DSP56003 `7b0e158` (tracked code files) | 665 | 100,745 (48,666 outside tests) |
| Previous, SourceForge trunk r1895 (`src/`, fetched today to `/tmp/prev-cmp/previous-trunk`) | 376 | 172,103 |

Three methods:

- **By program**, over every file on both sides (`automated/analyze.py`, `coverage.py`): shared identifiers,
  runs of equal numbers, runs of equal words in comments and strings, equal strings, and runs of equal
  statement shape with names removed and named constants replaced by their values. The last one is what
  finds a translation from C to Swift.
- **Check of the method.** I wrote a Swift transliteration of 50 lines of Previous's `rtcnvram.c` with all
  names changed (`automated/planted-self-test.swift`). The program found it three ways: a 51-token shape run,
  an 11-number run, and 67% of its statement tokens inside runs shared with Previous. MacXT's figure for the
  same measure is 0.85%.
- **By reading**, 25 pairs of MacXT module and Previous file, both sides in full, by three reviewing agents
  under one written instruction (`side-by-side/`). Each resemblance was classed H (hardware, a standard or
  NeXT's software dictates it), A (an arbitrary choice both share) or S (same sequence of steps), with both
  sides quoted. I checked nine of their findings against the sources myself; all nine quotes were accurate.
  Those nine are marked "checked" below. The rest I report as the agents wrote them.

I also ran the program over four older versions of MacXT and read MacXT's git history.

## 2. The first version was derived from Previous

MacXT has two unconnected histories: 712 commits from `4f9cee8` (10 December, "Establish local source and
regression-test baseline") to tag v0.1.6, and 375 commits from `e60a9d9` (16 December, "Clean Room") to today.

**A translated file.** `Sources/MacXT/SCC.swift` at `4f9cee8`, lines 67-82, against Previous `scc.c` 283-299:

```
MacXT 4f9cee8                                         Previous scc.c
write[channel][0] = 0                                 scc[ch].wreg[0] = 0x00;
write[channel][1] &= ~0xDB                            scc[ch].wreg[1] &= ~0xDB;
write[channel][3] &= ~0x01                            scc[ch].wreg[3] &= ~0x01;
write[channel][4] |= 0x04                             scc[ch].wreg[4] |= 0x04;
write[channel][5] &= ~0x9E                            scc[ch].wreg[5] &= ~0x9E;
write[0][9] &= ~0x20                                  scc[0].wreg[9] &= ~0x20;
write[1][9] &= ~0x20                                  scc[1].wreg[9] &= ~0x20;
write[channel][10] &= ~0xCF                           scc[ch].wreg[10] &= ~0xCF;
write[channel][14] = write[channel][14] & ~0x3C | 0x20   scc[ch].wreg[14] = (scc[ch].wreg[14]&~0x3C)|0x20;
write[channel][15] = 0xF8                             scc[ch].wreg[15] = 0xF8;
read[channel][0] = read[channel][0] & ~0xC7 | 0x44    scc[ch].rreg[0] = (scc[ch].rreg[0]&~0xC7)|0x44;
read[channel][1] = 0x06                               scc[ch].rreg[1] = 0x06;
read[channel][3] = 0                                  scc[ch].rreg[3] = 0x00;
read[channel][10] = 0                                 scc[ch].rreg[10] = 0x00;
interrupts &= ~Self.interrupt                         set_interrupt(INT_SCC, RELEASE_INT);
```

Fifteen statements, the same order, the same way of writing each. The functions that follow in the Swift
file (`hardReset`, `receive`, `send`, `dataRead`, `interruptVector`, lines 85-140) follow `scc_hard_reset`,
`scc_receive`, `scc_send`, `scc_data_read` and `scc_read_intvec` (`scc.c` 302-420) in the same order with the
same conditions. The program measures a 46-token shape run and 36 equal numbers in a row; 13.2% of the file's
statement tokens lie in runs shared with Previous.

**Values that are Previous's inventions**, and where they were in MacXT:

| Value (Previous source) | `4f9cee8` 10 Dec | v0.1.6 / `e60a9d9` 16 Dec | v0.1.12 19 Dec | Today |
|---|---|---|---|---|
| Turbo controller's control register starts at `0x0D17038F` (`tmc.c:498`) | `TMC.swift:15` | yes | no | no |
| Its system control word filled with `0x0FFF0F08` (`tmc.c:58`) | `TMC.swift:30` | no | no | no |
| Its timing registers `0x18<<25 \| 0x20<<19 \| 0x48<<12 \| 0x118` (`tmc.c:206-209`) | `TMC.swift:19` | no | no | no |
| Keyboard "magic" words `0x1000A825`, `0x10008826`, mask `0x7000FFFF` (`kms.c:193-197`) | `KMS.swift:197-199` | no | no | no |
| Floppy sector times 22000 / 11000 / 5500 µs, seek 200000 (`floppy.c:323-329`) | `Floppy.swift:114-122` | no | no | no |
| Turbo interrupt mask reads with `0xC22E7600` cleared (`sysReg.c:591`) | `BoardRegisters.swift:160`, named `turboMaskZeroBits` | yes | no | no |
| Gateway hardware address `52:54:00:12:35:02`, with the plan 10.0.2.0/24, gateway .2, name server .3, guest .15 (`slirp/slirp.c:18`, `slirp/ctl.h:2-21`; QEMU's plan too) | `UserNetwork.swift:23-43` | the address yes | no | no |

**The history says the same.** Commit `1732bff` (16 December): "Rename expressive names to Previous's shorter
ones". `8954344` and `ccc3c4e` the same day: "Move away from Previous's names". `522569a` (18 December): six
device rules re-derived, "Each rule matched the Previous emulator and had no source of its own". `ee4b94a`:
values in the Bt463 "were Previous's". `b5331ce`: the DHCP option order "was Previous's bootp.c's".

What I did not do: read every file of the old version by hand. The claim rests on one translated file, the
table above, the program's output for that version (`automated/out-4f9cee8/`) and the commit messages.

## 3. Today's code by program: nothing copied

| Measure | Result at `7db5dee` |
|---|---|
| Comment and string wording | 27 runs of 5 to 8 equal words; all are phrases such as "at the end of the". No sentence of Previous's. |
| Equal strings of 6 characters or more | 31: NetInfo property names (`trusted_networks`, `ip_address`, `serves`), NeXT paths (`/sdmach`, `/private/etc/fstab`), words such as "Cancel". |
| Identifiers | 133 spelled the same, 70 more after dropping case and underscores. All are system calls, Cocoa names or plain words (`sockaddr_in`, `NSWindow`, `checksum`). No Previous device name. |
| Runs of equal numbers | Longest in MacXT's non-test code is 9, small ascending numbers. No table of Previous's is in MacXT. |
| Statement shape, MacXT against Previous's hardware files | 0.85% of tokens in shared runs. Against Previous's unrelated code (GUI, debugger, disk tools) the figure is 0.71%; against its CPU code 1.17%. So the hardware figure is at the level of chance. |
| Longest shape run between a MacXT source file and a Previous hardware file | 21 tokens: assembling four bytes into a word (`DelayLoop.swift:68-70` ~ `dma.c:96-99`). |
| The seven values of section 2 | None present. |

Two of MacXT's tests still hold an older wording of a rule that has the same shape as Previous's code, while
the code under test was rewritten: the interrupt-level cascade (`InterruptPriorityTests.swift:5-13` ~
`sysReg.c:552-577`) and the three-byte multicast match (`ReceiveFilterTests.swift:56` ~ `ethernet.c:340-343`).
Both rules are the hardware's.

## 4. Today's code by reading: no translation, much re-derived

All 25 pairs: "no routine reads as a line-by-line translation".

| Group | Pairs | H | A | S |
|---|---|---|---|---|
| Chips: SCSI, SCSI target, floppy, clock, Ethernet, serial, RAMDAC, optical check bytes, optical drive | 9 | 85 | 37 | 4 |
| Board: DMA, KMS, DSP glue, ADB, timer, NBIC, printer, TMC, board values, machine and memory map | 10 | 75 | 21 | 5 |
| NeXTdimension, NetInfo/RPC, gateway services, TCP, shared folder, LAN bridge | 6 | 53 | 30 | 3 |
| Total | 25 | 213 | 88 | 12 |

- Six pairs resemble Previous only where hardware or NeXT's software dictates: Bt463 RAMDAC, the DSP's board
  side, ADB, the NextBus interface chip, the printer interface, and the board values. MacXT's TCP is not a
  translation of slirp's.
- Where the hardware leaves a value to the implementer, MacXT today mostly differs from Previous. Examples
  the readers quote: every default of the turbo memory controller (checked: `TMC.swift:10-26` ~
  `tmc.c:58-90, 206-214, 498`), SCSI interrupt delays and reset values, floppy status and error bytes, the
  NBIC control register at power-up, NVRAM byte 14 and bytes 4-9 and 17, all network addresses and names.
- Most H items carry a citation in MacXT's file to a data sheet, a NetBSD header, an RFC, or NeXT's ROM or
  kernel. I did not check those citations, and nothing was run, so a statement such as "what the ROM writes
  to a blank chip" (`NVRAM.swift:7`) is MacXT's claim, not my finding.

## 5. What is still shared with Previous

Of the 88 A items, the readers marked more than half weak or unsure. These are the ones I think matter,
because the choice is specific and MacXT's file gives no outside source for it.

| # | MacXT today | Previous | What is the same | Checked by me |
|---|---|---|---|---|
| 1 | `OpticalECC`: `Field.swift:1`, `Residues.swift:1-16`, `Grid.swift`, `ReedSolomon.swift:16-26` | `rs.c:19-21, 145-154, 339-378` | The whole code: Reed-Solomon (36,32), field polynomial $11D, roots 1, 2, 4, 8; 36 × 36 layout; columns encoded before rows, rows decoded before columns; `encode(sector, offset, step)` against `rs_encode_string(sector, off, step)`. MacXT's own header says "Manual: none held ... compatibility assumptions". The arithmetic itself is written quite differently (no table of Previous's). | yes |
| 2 | `BusAccess.swift:137` | `cpu/memory.c:632-636` | A read through a memory-write-function alias gives all ones for function 0 and 0 for the others. No source at the line. | yes |
| 3 | `Pacing.swift:10`; `Ethernet.swift:214-310, 293-295` | `ethernet.c:313, 480-578, 555-559` | 500 µs between looks at the chip; the periodic receive/transmit pass has the same steps in the same order; a send with nothing connected is "sixteen collisions". | 500 µs only |
| 4 | `Dimension.swift:183-185, 179-208` | `dimension.hpp:14`, `nd_devs.cpp:85, 293-301`, `nd_mem.cpp:400-418` | Memory controller identity `$10 \| slot`; its registers answer 4-byte accesses only; the reset bit clears itself and the rest of the written word is stored unmasked. | identity only |
| 5 | `SharedFolder`: `FileTree.swift:31, 209-216`, `FileProtocol.swift:175-176, 12-13` | `slirp/rpc/vfs.c:323-335, 376-381`, `nfs.c:315-320` | On "permission denied" the file is given owner read and write, opened again and the mode put back; the 64-bit file number is folded by XOR to 31 bits; a mode of 16 one-bits means "leave it"; sizes cut at $7FFFFFFF. Written differently; added 23 December (`56a28a6`); its NOTICE says RFC 1094 and an idea of MacXT2's. | yes |
| 6 | `NetInfo.swift:69-102, 169-178` | `slirp/rpc/netinfo.c:246-249, 424-429, 487-488, 529-532, 697-713` | Root has `master` then a three-octet `trusted_networks`; `/locations/ntp` has `server` and `host` set to one name; the mount has `dir` "/Net", `opts` "rw", "net"; instance always 1; STATISTICS is the one property "checksum"; the same 13 of 29 procedures answered. The order of the tree and the checksum differ. | no |
| 7 | `GatewayServices.swift:32, 49, 70-74`, `GatewayUDP.swift:45-62`, `ForwardedPorts.swift:92-173` | `slirp/bootp.c:33, 192`, `rip.c:65-145`, `socket.c:503-515`, `tcp_subr.c:1000-1032` | giaddr holds the gateway; lease 86,400 s; RIP default route every 30 s; gateway address stands for the Mac, name server read from `/etc/resolv.conf`; FTP PASV answer rewritten with a one-connection timed listener. Every address, name and constant else differs. | no |
| 8 | `NeXTDMA`: `ChannelState.swift:16-17, 43-46`, `Transfers.swift:94-102, 152-154, 224, 251-258, 317-320` | `dma.c:395-399, 447-448, 454-495, 700-705, 828-832, 1044-1061` | A fault clears ENABLE and sets COMPLETE and BUSEXC; misalignment is fatal for SCSI and Ethernet receive but masked with `& ~3` for sound out; the flush fills missing bytes with 0; the retrace interrupt is gated on the video channel's limit register. | no |
| 9 | `RTCSerial.swift:130-136`, `ClockFace.swift:17-18, 38-39` | `rtcnvram.c:80-89, 281-288, 827-833` | Clock control forced to $80 at a machine reset; only hours and weekday masked on write ($BF, $07); years past 1999 run the tens digit past 9. | no |
| 10 | `Channel.swift:50-64`, `SCC.swift:110` | `scc.c:321-348, 386-393, 407` | The character model (looped-back byte, when each pending bit is set) has the same steps; the vector register counts only when written through channel A. | vector rule only |
| 11 | `ModeParameters.swift:12-15, 51-63`, `SCSITarget.swift:173` | `scsi.c:245-268, 367-392, 731-736` | Made-up geometry of 32 sectors and 4 heads (MacXT attributes it to NeXT's driver); the format page's values; REQUEST SENSE of length 0 returns 4 bytes. | no |
| 12 | `KMS.swift:260-272`, `Transfers.swift:244-261` | `snd.c:459-490`, `kms.c:239-246`, `dma.c:694-727` | One round of sound out: same sequence, underrun bit $20 and the overrun interrupt when no bytes came. Waits and rates differ. | no |

Also at 5 ms: the optical drive's seek time starts from 5,000 µs on both sides (`OpticalDrive.swift:23` ~
`mo.c:1320`); MacXT's header says its times are its own.

How these got there I cannot tell from the code. For 1, the route is visible: MacXT's specification says it
"replaces the specification that was taken from the earlier code" (`OpticalECC/CLEANROOM_SPEC.md:6`), and the
earlier code is the version of section 2. `PROVENANCE.md` (lines 11-12) says the same of the device layer in
general: the specifications "were made by describing MacXT's own code as it stood, and most modules were then
written again from them". Behaviour passes through such a rewrite even when no line of code does.

## 6. The processor cores

- **By program:** no Previous wording, no identifiers, no tables. M68K against Previous's CPU code: 1.70% of
  statement tokens in shared runs (0.16% to 0.36% against the rest of Previous). The longest runs are opcode
  field extraction (`>> 3 & 7`) and the 32 floating-point predicates (`MC68040FPU.swift:260-276` ~
  `cpu/fpp.c:2111-2141`), which M68K's comment gives to Motorola's manual, Table 3-23. i860Xp and DSP56003
  are at the level of chance against Previous's `dimension/i860*` and `dsp/`.
- **Not read side by side** in this review.
- **Origin not checkable from git:** i860Xp has 2 commits and DSP56003 has 6, each starting from a finished
  snapshot on 21 December. They share 1% and 2-4% of their long code lines with the earlier I8602, DSP and
  DSP2 repositories, so they are different code from those.
- MacXT's history holds one statement on this. Commit `071d215` ("PROVENANCE.md: no mention of a C ancestor")
  removed the sentence "I860's own documentation records that it once had a C ancestor and was rewritten."
  That was about the earlier I860 package, not i860Xp. Previous's i860 core is under a non-commercial licence.

## 7. Not covered

- Any legal judgement of what the findings mean.
- MacXT's tests, documents, guest programs (`Guest/`), the app (`MacXTCore`) and the host packages
  (`MacXTHost`, most of `MacXTPlus`) by reading; they were compared by program only.
- Previous's CPU, DSP and i860 sources by reading.
- MacXT2, which MacXT cites as the source of several newer parts (shared folder, optical drive, memory banks).
- Whether MacXT's citations to manuals, NetBSD and ROM measurements are right.

## Files

Folder `~/Documents/MacXT-provenance/review/2026-12-24/`:

- `REPORT.md` (this file)
- `side-by-side/chips.md`, `board.md`, `dimension-network.md`: every resemblance with both sides quoted;
  `INSTRUCTIONS.md`: what the readers were told
- `automated/analyze.py`, `coverage.py`, `planted-self-test.swift`
- `automated/out-HEAD/`, `automated/out-4f9cee8/`: the program's output for today's code and the first version

Previous's source is in `/tmp/prev-cmp/previous-trunk` and was not copied anywhere.
