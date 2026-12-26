# Provenance

Where MacXT's code came from, what has been checked, and what is still open. This file is the
statement of record; where another file in the repository says something else about the
origin of the code, this one is meant.

## What the words in the repository mean

- **`CLEANROOM_SPEC.md`, `CLEANROOM_II.md`.** Behavioural specifications, named for their
  purpose: each is written so that someone who has not read the code could implement the
  module from it. They were made by describing MacXT's own code as it stood, and most modules
  were then written again from them. The name is not a claim about the origin of the code.
- **"Not a clean-room implementation"** (the `NOTICE.md` of the extracted modules,
  `EXTRACTION.json`). This is the accurate statement for the device layer. A specification
  taken from existing code carries that code's behaviour and constants with it, wherever they
  came from.
- **`[compat]`** in a specification marks behaviour that no manual held by the project gives.
- **"Evidence"** sections in a specification say what a rule was measured from.

## The comparison of December 2026

MacXT's tracked sources, with the M68K, I860 and DSP packages, were compared with the source
of the Previous emulator (SourceForge trunk, revision 1870; GPL, with an i860 core under a
non-commercial licence).

- No file, comment or message text of Previous is in MacXT, and no ROM or other binary.
- In the device layer much of the logic, and many values that no manual gives, are the same
  as Previous's: reset values, masks, delays, replies chosen by the emulator's author, and
  the order of special cases. An earlier pass on 10 December 2026 had found the same in the
  clock chip and the sound filter, and names had at one point been taken from Previous and
  were renamed again.

A resemblance of behaviour is not by itself a copy: two emulators of one machine must do what
its ROM and system software demand. The work below separates the two by measuring what the
guest software demands.

## Re-derived from measurement

Each of these was a rule or value that matched Previous and had no source of its own. Each
was taken apart on MacXT itself: every access the ROM (2.5 v66, 3.3 v74), NeXTSTEP 3.3 and
OPENSTEP 4.2 make to the register was logged, and the machine was run with the rule left out
or changed, comparing the registers and the picture after 600 million instructions on the
four boards, and the NetInfo calls served with the network on. What the guests do not look at
was removed; what they need is kept with the measurement written beside it.

| What | Outcome | Evidence |
|---|---|---|
| Sound attenuator (KMS commands $C4, $C2) | Rewritten as an 8-bit shift register from the logged pin traffic of the volume keys | `Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md`, "Sound attenuator: evidence" |
| TMC control, timing and identity registers | Control starts at 0; timing registers hold the screen size only; identity keeps the nine bits the ROM looks at | `Packages/MacXTBoard/NeXTTurboMemoryController/CLEANROOM_SPEC.md`, "Evidence" |
| Turbo interrupt mask (twelve bits always set, read as 0) | Removed: the mask is a plain register on every board | `Packages/MacXTMachine/CLEANROOM_SPEC.md`, 3.4.1 |
| Ethernet receive DMA | Only the saved limit is kept; saved next and the mark in next are gone. (The turbo rounding and nibble, gone too at first, are back since 24 December 2026 with NeXT's kernel code for them: "The same marks against MacXT2" below) | `Packages/MacXTBoard/NeXTDMA/CLEANROOM_SPEC.md`, 3.6 and "Ethernet receive: evidence" |
| Video retrace on the NeXTcube | Fires when the video channel's limit is not 0 | same file, `videoRetrace` |
| NetInfo domain | Directories from NeXT's own documentation and the guest's logged lookups, in MacXT's order; the `dns` machine entry is gone | `Packages/MacXTServices/UserModeNetwork/CLEANROOM_SPEC.md`, "NetInfo domain: evidence" |
| Optical storage processor and its block store ("ECC engine") | Written again as 23 registers and a store for one block with two commands, from the NeXTcube ROM's block test (NeXT's system test codes 81–86) and the logged traffic of the four boards. The drive-side states, the second buffer, the step timing, the error codes, the interrupt and the register mirrors are gone | `Packages/MacXTBoard/NeXTOpticalController/CLEANROOM_SPEC.md`, Part 4 |
| Check bytes of an optical block | Block layer written again; what the ROM's test settles (36 x 36, the count of 36) is separated from what it does not (field polynomial, roots, where the check bytes lie) | `Packages/MacXTChips/OpticalECC/CLEANROOM_SPEC.md`, Part 4 |
| NCR 53C90A SCSI controller (`ESP.swift`) | Written again from NCR's data manual, NetBSD's register headers and the logged traffic: the commands the guests give, the board's two registers as plain bytes with four working bits. The DMA status toggle, the registers reading 1, the mirrors, the hold after a reset, the queued second command, the FIFO's part in DMA transfers and the time-out that grew with the clock factor are gone; an unanswered selection takes 250 ms on every board | `Packages/MacXTChips/SCSI/CLEANROOM_SPEC.md`, Part 4 |
| Intel 82077 floppy controller (`Floppy.swift`) | Written again from Intel's data sheet, NeXT's media codes and the logged traffic: the ten commands the guests give, with a drive or with none (`DrivelessFloppy` is gone). Results follow the data sheet: seek end after an implied seek, missing address mark after two turns at a wrong data rate or with no disk, the polling interrupt after a reset, status register A's drive lines, the input register. The other commands, drives 1 to 3 and FIFO bytes during a command halt instead of being answered; the register mirror and the reset bit of the board's register are gone | `Packages/MacXTChips/Floppy/CLEANROOM_SPEC.md`, Part 4 |
| NVRAM image a machine starts with (clock chip RAM, `NVRAM.swift`) | Now what the ROMs write to a blank chip (measured on the four boards), with MacXT's boot command, "verbose test mode" and no "DRAM tests". Gone: the copy of the Ethernet address in bytes 4–9 (the field is not that, and frames carry the ROM's address without it), the "SCSI tests" bit, byte 17's console-slot and new-clock-chip bits. The memory bytes are board facts, measured | `Packages/MacXTChips/Clock/CLEANROOM_SPEC.md`, 3.2 and Part 5 |
| SCSI target's MODE SENSE (`SCSITarget.swift`) | Written again from the SCSI-2 standard and what the guests ask (three forms, hard disks only). A disk has the format device and rigid disk geometry pages and no others; the geometry is what NeXT's driver assumes for a disk that reports none (measured: 32 sectors of 1024 bytes a track, 4 tracks a cylinder, 3600 rpm), so 64 blocks a track where it was 32. Gone: the error recovery page with its retry count, the vendor page 0, the pages and the write-protect bit of a CD-ROM, the 20-byte geometry page. INQUIRY states SCSI-2 | `Packages/MacXTChips/Storage/CLEANROOM_SPEC.md`, 3.5 and Part 6 |
| NeXTdimension board (`Dimension.swift`, the blanking in `DimensionExecution.swift`) | Written again from NeXT's NextBus Interface Chip Specification, the code of NeXT's driver and the logged traffic of the board's ROM, NeXT's i860 kernel and the driver: main and video memory, 512 bytes of memory at $FF000000, the RAMDAC, control registers 0 and 1, the registers at $30 and $2000, the slot chip's Interrupt, Mask and ID registers, one vertical blanking 68 times a second. Gone: the 28F010 commands and data reads of the ROM (it is only fetched byte-wide after reset), the register at $20 and the sixteen at $1000–$10F0 with their alias, the stored data-path registers with their reset values and the IIC busy count, the "video" blanking and two interrupt pairs, the reset value 2, bus errors to the host, 4 MiB banks, the first retrace after 1 ms | `Packages/MacXTDimension/NeXTdimension/CLEANROOM_SPEC.md`, Part 6 |
| Board registers (`BoardRegisters.swift`, `BoardRegisterIO.swift`) and the per-board values (`CubeBoard.swift`, `StationBoard.swift`) | Interrupt levels from NeXT's `m68k/intr.h`. SCR1, SCR2 and the interrupt bits by the fields the ROMs' own monitor names; SCR1 now $00002002 / $00003002 (the type digit and the 25 MHz clock select, which the guests need or show) and $00004000 on both turbo boards (the 4 the turbo ROM tests for); SCR2 after a reset 0, and $00001000 ("vmode") on the NeXTstation Turbo Color, which needs it. Event counter as the ROM's own test reads it: 20 bits latched by the first byte. The NeXTstation Color's video command by NeXT's `C16_CMD` bits. Gone, each unused in every run or tried without: the floppy block's two identity bytes per board, the copy of SCR1 in the slot ID register on turbo boards, writes to the interrupt status and to the event counter, the one-shot retrace enable, bit $10 put into BMAP byte $34, the decode masks ($1EFFF, $1E1FF, the 8 KiB repeats), the first retrace after 1 ms, three of brightness's four bytes | `Packages/MacXTMachine/CLEANROOM_SPEC.md`, Part 6; `Packages/MacXTBoard/NeXTcube/CLEANROOM_SPEC.md` and `NeXTstation/CLEANROOM_SPEC.md`, 3.5 |
| Ethernet controller (`Ethernet.swift`: Fujitsu MB8795B, and the turbo boards' controller) | Written again from Fujitsu's data sheet, NetBSD's driver, the network start code of NeXT's ROMs (Rev 3.3 handles both controllers side by side) and the logged traffic. The MB8795B's registers are the data sheet's: which bits a written 1 clears, the "no bit" positions of the masks, the read-only collision count, the write-only reset register. The turbo controller differs where the ROM's code and the runs show it: a written 1 clears ready, which returns when a frame has gone; bit 7 of the transmit mode starts a transmission; register 6 shows a twisted pair with no link; on its other connector the receive status is not answered (the ROM probes for exactly that). Gone: the repeats of the block, the turbo boards' own address match (they get the data sheet's modes, as NetBSD writes them), bit 7 in a turbo read of register 6, the turbo write masks `$BE` and `$DF`, the clearing of receive mode bit 7, and the pass every 500 µs or 40 µs: passes are now spaced by the time a frame takes on a wire of the chosen speed | `Packages/MacXTChips/Ethernet/CLEANROOM_SPEC.md`, Part 4 |
| Keyboard, mouse and sound interface (`KMS.swift`) | Written again from NeXT's own software: the kernel's routines for these registers, read under the names of its symbol table (`mon_send`, `km_send`, `evintr`, `nmi`, `km_reset`, the volume routines), NeXT's sound driver, the ROMs' keyboard code and sound out test, and NeXT's documentation of the keyboard's special keys and of the volume, speaker and filter. Twelve registers, once; the bits the software sets, tests and clears; the commands it sends, and a refusal for any other. The key and mouse words are as the kernel decodes them. The attenuator, measured before from the volume keys, is now the kernel's own routine: bit 7 the right channel, bit 6 the left, 43 less the level. Changed behaviour: the ~ key raises the NMI with the right Command key and its word can be read, so both Command keys open the mini-monitor and the right one alone the restart panel, as NeXT documents (before, all three combinations opened the panel). Gone: the status byte and the request bit, the stored data and spare bytes, the repeats of the block, two ways to reset the interface, the keyboard's settable address, the read of a device by `$C5`, the underrun by command in loopback, the rule that an underrun cannot be cleared while sound plays | `Packages/MacXTBoard/NeXTKMS/CLEANROOM_SPEC.md`, Part 4 |
| The board's side of the DSP (`DSPBoard.swift`) | Written again from Motorola's manual for the chip's host port and, for what the board adds, from NeXT's own: the ROM monitor's names for the DSP's bits of SCR2, the kernel's routines that reset the DSP, let its interrupt through and start its DMA, NeXT's "Details of the DSP" and its description of the unpacked DMA mode, and the DSP programs of NeXT's sound library. The DSP has 8192 words of private memory, as NeXT documents the machines, where it had 32768; the memory keeps its contents across its switch. One interrupt, level 4, enabled as the kernel enables it on each kind of board. DMA in the chip's three modes; unpacked words right-justified in four bytes on a turbo board, and refused on the others, where NeXT's kernel calls the mode broken. Gone: the level 3 interrupt, the interrupt to the DSP when a DMA block ends (NeXT's own DSP programs have no handler for it), the repeats of the host port, the other boards' unpacked layout, the cap on DMA bytes that grew with the clock. Sounds played through the DSP are the same byte for byte on the four boards under both systems | `Packages/MacXTBoard/NeXTDSP/CLEANROOM_SPEC.md`, Part 4 |
| System timer (`Hardclock.swift`) | Written again from NetBSD's names for its registers and bits, the ROMs' system timer test (NeXT's test codes C2 and C3) and the kernel's `_set_timer` and interrupt routine: three registers, once; "update" loads the counter from the count bytes, "enable" lets it count down a microsecond at a time; at 0 it interrupts, reloads and goes on; reading the control byte takes the interrupt back. A write of the control byte no longer takes it back as well (no software relies on it), and the counter is 0 after a reset where it was $FFFF | `Packages/MacXTBoard/NeXTHardclock/CLEANROOM_SPEC.md`, Part 4 |
| ADB controller of the turbo boards (`ADB.swift`) | Written again from NeXT's own ADB code, the same in the Rev 3.3 ROM and the kernel (`adb_initialize`, `adb_talk`, `adb_listen`, the poll): a reset and a command each report that they are done, a written 1 clears the report, and with no device on the bus the status says nobody answered. Gone: the interrupt to the CPU (no guest ever sets the mask), the status bits and the refusals built on them, the write that set events, the kept registers | `Packages/MacXTBoard/NeXTADB/CLEANROOM_SPEC.md`, Part 4 |
| Printer interface (`Printer.swift`) | Written again from NeXT's kernel: `lpr_send` is the monitor's `mon_send` at this address, and the printer driver (`np_attach`, `np_power_on`, `np_recv`) shows each bit it uses. With no printer: the power bit and the line's enable are kept, a command goes nowhere, nothing is received, no interrupt. Gone: the replies the earlier module made up for a looped-back line (commands $C4, $E7, $0F, $07), which no guest uses, with their status bits and interrupt; the reset on disable; the repeats of the registers | `Packages/MacXTBoard/NeXTPrinterInterface/CLEANROOM_SPEC.md`, Part 4 |
| NextBus interface chip of the NeXTcube (`InterfaceChip.swift`) | Written again from NeXT's *NextBus Interface Chip Specification*: the Control register (IGNSID0, STFWD, RMCOL; STFWD set at power up) and the write-only ID register on the board's bus, and over the NextBus the Interrupt register, the Interrupt Mask and the ID a byte to a word. The ROMs' and the kernel's probe ("NBIC present") is the check. The Control register was 0 at power up and kept all 32 bits; the chip answered bus errors through 64 KiB, now it is its two words | `Packages/MacXTBoard/NeXTInterfaceChip/CLEANROOM_SPEC.md`, Part 4 |
| DMA controller (`DMA.swift`; `SCSIDMA.swift` is gone) | Written again from NetBSD's cpu.h and nextdmareg.h, which carries NeXT's own dma.h (the channel's registers as struct dma_dev, the CSR bits, a buffer beginning on a long and ending on a quad longword), from NeXT's kernel (`dma_start`, `dma_intr`, the SCSI driver's eight flushes on the older chip and one on the turbo boards) and from the logged traffic. The channels are named by NetBSD and keyed by their interrupt bits; the registers follow struct dma_dev for every channel. The SCSI channel moves a line (to the next 16-byte boundary) at a time; the older chip's flush writes a long, the turbo boards' the rest of the line. CLRCOMPLETE leaves a stopped channel complete on both chips (measured: on the older chip both systems need it). READ shows in the CSR. Sound out hands over the whole buffer. Gone: the 16-byte burst queue and its offset, the per-service burst count, the bit-12 alias, the saved-next copy on Ethernet transmit, the 64 KiB cap and the stripping of bit 30 from the transmit limit, the 2048-byte sound pieces, the start rule for the memory channels | `Packages/MacXTBoard/NeXTDMA/CLEANROOM_SPEC.md`, Part 4 |
| Bt463 RAMDAC host interface (`Bt463.swift`) | Written again from NetBSD's `bt463reg.h` (the four ports, each register's address and number of cycles, 528 palette entries) and the logged traffic of ten runs (the two colour stations and the NeXTdimension, both systems and the ROMs). The guests write the address, palette, command, mask and window registers and read back only the test register, once. Gone, and Previous's: the ID ($2A) and revision ($0A) values nobody reads, and the window type entry held back until its third byte. Same registers and same picture, pixel for pixel, in all ten runs | `Packages/MacXTChips/RAMDAC/CLEANROOM_SPEC.md`, Part 4 |
| Z8530 SCC: a write of WR1 clearing pending interrupt bits (`SCC.swift`) | Removed. It matched Previous's `scc_write_mode`, which carries the comment "FIXME: check if this is correct", and Zilog's technical manual (00-2057-03) does not give it: a pending bit is cleared by the Reset Tx Interrupt Pending command, a read of the data register, Error Reset, Reset External/Status Interrupts, or a channel or hardware reset. The guests (twelve runs) never write WR1 | `Packages/MacXTChips/Serial/CLEANROOM_SPEC.md`, Part 6 |
| DHCP option order (`GatewayServices.swift`; DHCP itself was removed on 24 December 2026) | The replies list their options in the order of RFC 2132's option numbers (mask, router, DNS, host name, lease, server identifier). The earlier order (server identifier first, the lease before the host name) was Previous's `bootp.c`'s; a client may not depend on an order | `Tests/MacXTTests/NetworkTests.swift` |
| Optical DMA channel | The 16-byte burst loops are gone: plain bytes between main memory and the block store | `Packages/MacXTBoard/NeXTDMA/CLEANROOM_SPEC.md`, 3.7 |

Only the non-turbo NeXTcube uses the block store: both ROMs run its test only on machine types
0 and 2, and neither turbo board's ROM or kernel was seen to give it a command.

Left as assumptions and marked so in the specifications: the attenuator's step size (which of
its two select bits is the left channel is settled: NeXT's kernel sends the left count with
bit 6); the values of the nine identity bits of the TMC;
the field polynomial and roots of the optical block's check bytes and where they lie in the
block.

## Replaced after MacXT2, 24 December 2026

The review of 24 December 2026 (`PROVENANCE_REVIEW_2026-12-24.md`, section 5) listed what MacXT still
shared with Previous without a source of its own. These were gone through with MacXT2 open beside MacXT
and Previous closed. MacXT2 is the same author's separate project; its own `Documentation/Provenance.md`
says what it was written from and how far that can be shown.

| Item of the review | Now | Specification |
|---|---|---|
| 1 Optical check bytes | Written again after MacXT2's `SectorErrorCorrection`: rows before columns when made, rounds over columns and rows when corrected, the rows' own check bytes not counted. The field and the roots: see below | `MacXTChips/OpticalECC` |
| 2 Read through a memory-write function | Bus error. Nobody reads there | `MacXTMachine`, 3.2.3 |
| 3 Ethernet | No round by the clock and no 500 µs: the chip acts when the guest starts a transfer and when a frame's time on the wire is over. A frame sent with nothing attached is gone without "16 collisions" (but see below); the network is on whichever connector the software uses | `MacXTChips/Ethernet`, 3.4, 3.7, 3.8 |
| 4 NeXTdimension's $10 OR slot | **The value stays**: MacXT2 has the same, from the board's ROM, and real boards print "Memory Controller step 1". Its sources now stand beside it. Narrower reads and the blanking bit are MacXT2's way. The reset bit still clears itself, as in MacXT2 | `MacXTDimension/NeXTdimension`, 3.4, 3.5, 6.8 |
| 5 Shared folder | Files kept open for writing, not `chmod` and a second try; files numbered in the order they are met, not a folded number; 32 one-bits for "leave it", as RFC 1094 has it and the guests send it. The 2 GB limit stays: MacXT2 has it, for NEXTSTEP counts bytes in 32 bits | `MacXTPlus/SharedFolder` |
| 6 NetInfo | MacXT2's directories and answers, by NeXT's `ni_prot.x`: no `trusted_networks`, instance 0, checksum 0, every procedure answered. `server` and `host` of `/locations/ntp`, and the mount's `dir` and `opts`, stay: NeXT's ntpd and autonfsmount(8) ask for them | `MacXTServices/UserModeNetwork`, 4.12 |
| 7 Gateway | BOOTP sends the request back as the reply, to everyone; DHCP with its one-day lease is gone; an FTP session's port lasts as long as the session, not a minute. RIP every 30 seconds stays (RFC 1058 and NeXT's `routed.h`), as do the gateway standing for the Mac and the rewriting of FTP's PASV answer, which MacXT2 does not have | same, 4.6, 4.14 |
| 8 DMA | No halt for a buffer off its boundary and no masking for sound; the flush writes what the line holds, no zeros; the retrace interrupt needs NeXT's own limit, $EA. A fault still clears ENABLE and sets COMPLETE and BUSEXC, as in MacXT2 | `MacXTBoard/NeXTDMA`, 3.4, 3.5, 3.7 |
| 9 Clock chip | A machine reset leaves the clock's control as it is; no masks on the time registers. Years past 1999 stay as they were: NEXTSTEP's kernel decodes the byte so (`_bcd_to_byte`) | `MacXTChips/Clock` |
| 10 Serial chip | MacXT2's receiver by Zilog's manual: enabled by WR3, a queue of three, the interrupt modes of WR1; one vector for both channels | `MacXTChips/Serial`, 4 |

### The rest of the review, the same day

What had stayed, items 11 and 12, and the entries the review's readers marked weak or unsure. The entries
were gone through from MacXT's side only: a script took the MacXT file and line out of each and cut off
the rest, so Previous's side was not read.

| Item | Now | Basis |
|---|---|---|
| Optical field and roots | $12D and the powers 126 to 129 of its alpha, where they were $11D and 0 to 3 | Standard ECMA-153, annex G. **Still not known to be NeXT's**: no document that says was found |
| Optical layout, 36 x 36 | stays | the ROM's test: 1296 bytes, and the count of 36 |
| NeXTdimension's $10 OR slot | stays | the board's ROM and what real boards print; a machine fact |
| 16 collisions | back, on the thin wire of the boards that are not turbo and nowhere else | Fujitsu's data sheet; NEXTSTEP's `_en_tx_dmaintr`, which tests the bit on that connector. Leaving it out cost a NeXTcube with no network 13 seconds |
| 11 Disk geometry | stays: 32 sectors of 1024 bytes, 4 tracks a cylinder | measured: what NeXT's own driver takes for a disk that reports none (`MacXTChips/Storage`, 6.3) |
| 11 REQUEST SENSE with no room | nothing is sent, where it was four bytes | SCSI-2, 7.2.6 |
| 12 A round of sound out | blocks of 256 bytes, and the buffer done with its last bytes; it was the whole buffer, done when the next was asked for | MacXT2; NeXT's sound driver for the underrun bit |
| DSP's clock | 25 MHz on every board, where it was 50 and 66 | MacXT2's figure; no document gives one |
| Optical drive's seek | 1 ms and 17 us a track, where it was 5 ms and 16 | MacXT's choice; no figure of the maker's is held |
| The Mac's name server | from the system configuration, not `/etc/resolv.conf` | SCDynamicStore |
| Clock years past 1999; RIP every 30 seconds | stay | NEXTSTEP's `_bcd_to_byte`; RFC 1058 and NeXT's `routed.h` |
| Rewriting FTP's PASV answer | stays: the address in it is one only the guest and the gateway can reach | RFC 959 |

The other weak or unsure entries were read and left as they are. They concern the SCSI chip's and the
floppy controller's order of steps and halts, the RAMDAC's address counter, the serial clock line, the
system timer standing at 0, reset values, the poll list, empty memory banks, TCP's closing and port numbers,
NTP's fields and the packet filter's program. Each module's specification gives the manual or measurement
for its rule, or marks it [assumed], [compat] or MacXT's own; those marks are where doubt remains.

### The marks "assumed" in those modules, looked up on 24 December 2026

Every rule that the specifications of the modules in the review's list mark **[assumed]** was taken
in turn and a document looked for: on the NeXTSTEP 3.3 Developer disc and system disk, in NeXT's
kernel and WindowServer by their symbol tables, in the three ROMs, in NetBSD, and on the web
(manufacturers' data sheets, BYTE, standards, patents). Previous was not opened. Where the web
offered another emulator's code or notes as an answer, it was not taken for a source.

| Module | Marked assumed | Outcome |
|---|---|---|
| Memory-write functions (`MacXTMachine`, 3.2.2, 3.2.3, 6.9) | what a read through one gives | **Stays assumed** (bus error). NeXT's header calls each of the eight a write function; nothing says what a read gives. No system reads through one |
| the same | not marked, and found wrong by the documents: which function is at which address, and what "AB" leaves | **Changed.** NeXT's names for the addresses (in NetBSD's `cpu.h`) put "A+B-AB" at $0C000000 and $10000000 and "AB" at $0F000000 and $1C000000: the opposite of the order MacXT had, which had no source. What each leaves in a pixel is now what NeXT's own software versions of the four leave (`_WF1ConLine` to `_WF4ConLine` of NEXTSTEP 3.3's WindowServer): the same as before for three, and for "AB" the product cut down where MacXT rounded it. Neither system writes through a function on the NeXTcube, so no picture changes |
| Clock chip (`MacXTChips/Clock`, `CLEANROOM_II.md` 2.1, 4.2, 4.5) | which status bit the Power key sets; a year before 1900 | **Motorola's data sheet found** (MC68HC68T1/D, Rev 2) and the whole chip read against it: the address map, the burst's two wraps, the BCD forms, the status register's bits and its reset by a read, "interrupt true" at bit 3, start/stop and power down are the data sheet's. Still assumed: that "interrupt true" comes alone for the key (the data sheet's three sources are all switched off by NeXT's software, and the kernel does not look). A year before 1900 is MacXT's own, the data sheet's year being 00 to 99 |
| Optical check bytes (`MacXTChips/OpticalECC`, Part 4) | the field and the roots; that the check bytes come last; the order within a codeword | **Stay assumed.** Found: BYTE, November 1988, has the 1296 bytes ("one of two 1296-byte buffers") and "30 percent overhead". No document names the code |
| Optical storage processor (`MacXTBoard/NeXTOpticalController`, 3.1, 3.3, 4.2) | registers read as written; the store's first contents; commands with mode bit 6 clear; single bits of the status cleared; a new command drops a waiting one; the time a block takes | **Stay assumed.** BYTE's two buffers are noted; it gives no register or command |
| Ethernet (`MacXTChips/Ethernet`, 3.2, 4.6) | the turbo controller's transmit status after a reset; masks, modes and address 0 after a board reset; the turbo receive mode's bits 6 to 2; when the turbo receive status is answered | **Stay assumed.** No document on the turbo boards' controller exists that was found. (The receive mode's bits 1 and 0 were then settled from NeXT's kernel: next section) |
| NeXTdimension (`MacXTDimension/NeXTdimension`, 3.1, 3.2, 3.8, 3.12) | that the host's reset reaches the board; other slots read 0; a write to the slot chip's read-only registers; 1 ms of blanking | **Stay assumed.** For the blanking an indication only: 61 kHz and 68 Hz, as a forum quotes them for NeXT's 21-inch display, give 1.07 ms |
| DMA (`MacXTBoard/NeXTDMA`, 3.1, 3.3, 3.6, 3.7) | the address registers answering where saved copies would lie; which addresses fault; a transmit limit before next; the optical channel's direction bit | **Stay assumed.** Nothing beyond NeXT's `dma.h` as NetBSD has it |
| Shared folder, NetInfo and gateway, serial chip | nothing is marked assumed | — |

So of the review's list one thing changed (the memory-write functions, which the review had not
named: it named the read), one module got its manual (the clock chip), and the rest stand as they
were, each with where it was looked for written beside it in its specification.

### The same marks against MacXT2, 24 December 2026

After the search above, MacXT2 was read for every rule that had stayed assumed: what it does, and
what it gives as its source. MacXT2 was only read. Where it named a routine of NeXT's ROM or kernel,
the routine was read in a disassembly made here, with the names of the kernel's own symbol table,
before anything was taken.

| Rule left assumed | MacXT2 | Outcome |
|---|---|---|
| Memory-write functions: a read; the levels | has no memory-write functions: nothing answers at those addresses | nothing to take |
| Clock chip: the Power key's status bit | has NeXT's other clock chip, the MCCS1850, where the kernel's `_rtc_intr` takes status bit 0 for the key | nothing for the MC68HC68T1: for it the same routine returns without looking at a bit. Stays assumed |
| Optical check bytes: field, roots, layout | $11D and the roots 0 to 3, which its own header calls assumed | nothing to take; ECMA-153's stay |
| Optical storage processor (six rules) | four as in MacXT; no mode bit 6; an empty store before the first fill. No source for the two | **two rules got NeXT's kernel beside them**: register 6 is written `$80` OR the drive for every block that goes by the disk (`_od_issue_cmd`, `_od_drive_cmd`), and register 4 is answered with `$FC` over a kept byte (`_odintr`). Both still marked assumed for what the kernel does not show |
| Turbo Ethernet: receive mode | bit 0 takes every frame, bit 1 the board's own and every group address; from the kernel's `_encontrol` | **Changed.** `_encontrol` writes `$A1` to a turbo board where it writes 3 to the MB8795B, and `$A2` where it writes 1 or 2: mode 1 there takes every frame. MacXT had the MB8795B's mode 1 on both |
| Turbo Ethernet: transmit status after a reset; what a board reset clears; when the receive status is answered | 0; masks and modes but not the address; always. No source for any | stay as they are, assumed |
| NeXTdimension (four rules) | two as in MacXT; blanking 0.735 ms, "assumed" in its own words; other slots reach the CPU board's bus. No source | stay; noted in the specification |
| DMA (four rules) | three as in MacXT; an Ethernet transmit limit before next sends nothing and is no bus error. No source | stay |

**Found on the way, and not among the marks:** where a received frame ends on a turbo board.
MacXT2 cites the kernel's `_dma_intr` and `_en_recv` for it, and they say what it says: for a
receive channel that has stopped, the frame's end is the channel's next address, less sixteen,
plus the four bits of the controller's register 7. MacXT had had this rule at first, had no
source for it, and took it out on 18 December when a start looked the same without it. It was
not the same: NEXTSTEP 3.3 on the NeXTcube Turbo and the NeXTstation Turbo Color counted one
packet "with size smaller than minimum" after each start. The rule is back (`NeXTDMA` 3.6,
`Ethernet` 3.1 and 3.6), the count is 0, and the test `whereAReceivedFrameEndedIsWhereTheKernelLooksForIt`
does the kernel's sum on the four boards.

Seen in MacXT2 and left: a block the optical store cannot put right sets bit 7 of register 4 and
bit 0 of register 10 there. The kernel confirms the meaning of the bit (error 3, "ECC"); MacXT
does not model it, and no guest gives the store such a block.

The kernel's routines as read, and the runs: `~/Documents/MacXT-provenance/evidence/macxt2-marks`.

**Optical check bytes, asked once more online.** No document gives the field polynomial or the
roots of NeXT's check bytes. MacXT2's $11D with roots 0 to 3, which its own header calls assumed,
is the textbook default (the CD-ROM's field, and a usual choice in tutorials). The one page
that has it for this drive is another emulator's code, described there as a port of the
Previous emulator's, so it is the same assumption again and no source; it was not opened. NeXT's
published hardware information is reported to have called the link between drive and board
proprietary. MacXT keeps ECMA-153's $12D and powers 126 to 129, marked assumed: a published
standard for such disks, not known to be NeXT's. The NeXTcube ROM's test passes with either. A
specification of NeXT's or Canon's for the storage processor, or one 1296-byte sector from a
real NeXT optical disk, would settle it. What was found, source by source:
`Packages/MacXTChips/OpticalECC/CLEANROOM_SPEC.md`, 4.1.

### MacXTBoard once more, 26 December 2026

`PREVIOUS_COMPARISON_BOARD.md`: the serial block and video memory no longer repeat, the optical drive's average
seek is the published one, the turbo memory controller's registers have NeXT's ROM and kernel beside them, and
six rules are listed that matched Previous and had no source. Five of them are now the rules of MacXT2, the same
author's own code; the sixth (a reset leaves the DMA chip's address registers) is the same in both.

## Reviewed side by side; resemblance found; not yet re-derived

None left: the last of them, the DMA controller, was re-derived on 19 December 2026.

Nothing is left under this heading: the Z8530, the Bt463, the memory map and samples of the I860
and DSP were read side by side on 19 December 2026 (below).

## Side-by-side readings of 19 December 2026

Made with Previous trunk r1870 open beside MacXT at `bec47b5`. An engineering comparison, not
legal advice.

- **`GatewayServices.swift` (BOOTP/DHCP, RIP, NTP, local names).** Written differently
  (Swift byte arrays against C structs and mbufs). What matched: the order of the DHCP options
  (an arbitrary choice: now changed, table above); a lease of 24 hours; the "NeXT" cookie
  echoed with version 1; RIP as one broadcast of a default route with metric 1; NTP stratum 1,
  version 1. The last four are what the NeXT systems and RFCs 1058 and 1305 call for. NTP's
  precision byte ($EC, Previous $EE), reference identifier ("LOCL", Previous "PREV") and
  timestamps differ; Previous's invented reference time and drift are not in MacXT.
- **`NetInfo.swift`.** The program numbers (100026, 200100000, 200100001), ports 986 and 987
  and procedure numbers are NeXT's protocol. The directory content overlaps Previous's
  `netinfobind.c` (`master`, `trusted_networks`, machines with `ip_address` and `serves`,
  `mounts`, `locations/resolver` and `locations/ntp` with `server` and `host`); these are the
  names NeXTSTEP asked for in the logged lookups (`522569a`). MacXT's order differs (locations,
  machines, mounts against machines, mounts, locations), as do what the gateway serves
  ("./network" only) and the checksum (a count, 36, where Previous sums the strings). Left as
  it is: the key names are what the guests look up.
- **Z8530.** The reset values, the vector's status bits and the pending-bit priority are
  Zilog's (Table 4-2 and the register chapters of the technical manual) and are the same in
  any emulator. One arbitrary rule matched and was removed (table above). A trace of twelve
  runs shows the guests use only the hardware reset, WR3 to WR5 and WR9 to WR15, a loopback
  byte on each channel, RR0 and the data register.
- **Bt463.** The register map is NetBSD's `bt463reg.h`; the arbitrary parts that matched
  Previous (ID and revision values, the held window entry) were removed (table above).
- **M68K (MIT repository, `6cf38e8`).** Four places cited MAME's `m68kfpu.cpp` and
  `m68ki_exception_address_error` instead of a manual. Now from Motorola's own: the 32 floating-point predicates
  (M68000PRM, Table 3-23, every equation checked against the code); the FDBcc displacement
  base ("the address of the displacement word", M68000PRM); the MC68881 and MC68882 idle
  frame (MC68881/MC68882 User's Manual 6.4.2.2 and Figures 6-4 to 6-6: the BIU flags are
  now $7C00FFFF, from the manual's bit definitions, where MAME's $78000000 had bit 26 clear,
  which the manual calls an operand transfer pending); and the MC68020/MC68030 address error
  frame (MC68030UM 8.1.3 and 8.2.1: the fault bits clear and the rerun bit RC set, SSW $2000,
  where the code had a data read of program space, $0066). The 68040's frame is checked
  against MC68040UM 8.2.2. The M68K tests that read the SingleStepTests data (generated with
  MAME's 68000) use its output as test vectors and contain no MAME code.
- **Automated pass again** (`/tmp/prev-cmp/audit3`): 0 identical files, 0 structure matches
  at 16 tokens; 101 shared identifiers (generic words and ISA names), 16 constant runs
  (small ascending tables), 26 comment shingles (manual wording), 53 shared strings (UI words,
  NeXT paths, NetInfo keys), 152 rare constants (not gone through one by one).

## The 152 rare constants, read one by one (19 December 2026)

The audit lists every number of 1,000 or more in MacXT's, M68K's, I860's and DSP's sources
that appears in at most three of Previous's files (152 values). Each was looked up in its
context. None is a *name*: the names around them (`noAnswer`, `nbicID`, `standardColumns`,
`revolution`, `network`, `romConstants`, ...) are MacXT's own and differ from Previous's
(`ND_NBIC_ID`, `CTL_NET`, `FLP_SEEK_TIME`, ...), so no renaming is called for. Each *value* falls
in one of these classes, with its source:

| Class (examples) | Source |
|---|---|
| 68k instruction encodings and masks (`$4E71` NOP, `$4E73` RTE, `$4180` CHK, `$F620` ...; `$FFF8`, `$F1C0`, `$FE00` opcode masks; `$800`-`$807` MOVEC control register numbers) | Motorola's M68000 Family Programmer's Reference Manual (instruction formats, Appendix A; MOVEC register numbers) and the MC68040/MC68030 manuals |
| 68k register masks and MMU descriptor masks (`$3313` 68030 CACR, `$80008000` 68040 CACR, `$FFFFE364` TTR, `$FFFFE000`/`$FFFFF000`/`$FFFFFF80`/`$FFFFFFF0`/`$FFFFFFFC`, `$FFFF0003`, SSW `$4400`/`$8400`/`$E400`, `$0FFFFFF8`/`$0FFF00F8` FPSR) | MC68030 User's Manual 6.3.1 and chapter 9 (descriptors); MC68040 User's Manual 3.1 (TTR, descriptors) and 4.2 (CACR); MC68881/MC68882 User's Manual 2.3 (FPSR). Each mask was compared with the field list; the comments now name the manual |
| FMOVECR constants (pi, e, logarithms, 10^1 ... 10^4096) | Computed from their definitions to 1,200 digits (M68K `f655b26`): the manual names the offsets and gives no digits. Four entries (log10(2), e, log10(e), 10^2048) had rounding indicators taken from Motorola's FPSP tables and are now the computed ones |
| ARM64 instruction words used by the trace compilers (`$14000000` B, `$B4000000` CBZ, `$1F000000`) | Arm Architecture Reference Manual (A64 encodings) |
| i860 and DSP56001 opcode masks (`$FFFF00`, `$030000`, QuietLane masks) | Intel i860 PRM opcode map; Motorola DSP56000 Family Manual Appendix A |
| NeXT device register addresses and address ranges (`$02004050` ... `$0201C003`, `$02020000`, `$020C0000`, `$02100000`, `$02200000`, `$02208000`, `$0B000000`, `$0C000000`, `$2C000000`, `$0F000000`, `$14000000` ...) | NetBSD `sys/arch/next68k/include/cpu.h` (BSD licence), already named in `NOTICE`; the ROM's own `$021xxxxx` addressing (`PROVENANCE.md`, sources found on the way). They are the machine's addresses: every NeXT emulator and NetBSD uses the same ones |
| NeXTdimension and NBIC values (`$C0000001` ID, `$FFFFFFE8` slot chip, `$FFF00000` ROM, `$F0000000` slot nibble) | NeXT's NextBus Interface Chip Specification chapter 4 (ID format, last bytes of the slot space); the board's ROM mapping measured (`NeXTdimension/CLEANROOM_SPEC.md` Part 6) |
| Video geometry (`1120`, `1152`, `$5800`/`$800` reserve) | NeXT's video header on the Developer disc (row lengths) and NeXT's documentation of the displays |
| Network values (RPC program numbers `100026`, `200100000`, `200100001`; NTP epoch `2208988800`; MSS `1460`; Ethernet frame `1518`; speeds `2500`) | `bootparam` in Sun's RPC numbers (RFC 1831 registry); NeXT's NetInfo protocol numbers (the guests' own calls; logged); RFC 868 and RFC 1305 (epoch); RFC 879 (MSS); IEEE 802.3 (frame length) |
| Calendar and time arithmetic (`1900`, `3600`, `86400`, `719468`, `146097`, `36524`, `1460`) | The civil-from-days algorithm (Howard Hinnant, public domain) and the clock chip's year-since-1900 field (measured; Motorola's MC68HC68T1 data sheet, held since 24 December 2026, gives the year as 00 to 99) |
| Media sizes and timings (`737280`, `1474560`, `2949120` floppy sizes; `200000` one revolution at 300 rpm; `500000`; `44100`; `1000000`) | Intel 82077SL data sheet and NeXT's `fd_extern.h` (sizes, rates); 60 s / 300 rpm; the CD-DA sample rate |
| Standards and magics (`$EDB88320` CRC-32, `$11954` FFS magic, `$5000_0000` KMS "nothing answered") | IEEE 802.3 (CRC-32); the BSD fast file system (`fs.h`, the magic of the disks NeXT uses); the KMS word is measured (`NeXTKMS/CLEANROOM_SPEC.md` Part 4) |
| Test patterns and sizes (`$01234567`, `$12345678`, `$89ABCDEF`, `2000`, `30000`, `65534`) | Arbitrary, used by test tools and window placement; no source needed |

Some values sit in two classes.

**Network plan changed.** The user-mode network's plan was 10.0.2.0/24 with gateway .2, name server
.3, guest .15 and gateway MAC `52:54:00:12:35:02`: the plan QEMU's user networking documents, which
Previous's slirp also uses, and which no NeXT manual gives. It is now 10.7.4.0/24 (a private
range, RFC 1918) with gateway .1, name server .53, guest .20 and the locally administered gateway
MAC `02:4D:58:54:00:01` (RFC 7042 for the local bit). The addresses are MacXT's own choice; nothing
depends on them but the guest tools, whose compiled copies of the gateway address were changed
in `Guest/MacXTTools.img` to match their sources.

**Rule from now on.** A hardware or protocol value is cited to a manual or standard, or to a
permissively licensed source (NetBSD, BSD-licensed; MIT repositories), in a comment at the point
of use; a value with none is measured and says so in the module's specification.

## Side-by-side readings of I860, DSP and the memory map (19 December 2026)

Manuals fetched for these readings (bitsavers.org): Intel's i860 Programmer's Reference Manual
(240329-003) and i860 XP data book (240874-001); Motorola's DSP56000/DSP56001 User's Manual
(1990) and DSP56000 Family Manual (1995). Text copies are in `~/Documents/MacXT-provenance/manuals`.

What was done, and how far it goes:

- **Automated, finer than before** (`/tmp/sbs/fine.py`): every 6-token window of the I860 sources
  and of the DSP sources, identifiers abstracted and numbers kept, against every window of
  Previous's `i860dec.cpp`, `i860.cpp`, `i860.hpp`, `dsp_cpu.c`, `dsp_core.c`, `dsp.c` and their
  headers. The windows that matched (3,531 in the I860, 1,835 in the DSP) are fragments of one
  statement (`x = 4`, `y >> 3 & 7`, shift counts, bit-field extraction), none a sequence of
  statements. Case-insensitive identifier overlap of seven characters or more: none in the
  I860 (`continue default private`), none in the DSP but language keywords and `address`,
  `overflow`, `registers`. Four-word comment runs shared: 12 in the I860, 2 in the DSP; seven of the
  I860's were MacXT comments that quoted the manual's facts in words close to MAME's and are
  now reworded (I860 repository, d808b8f); the rest are the manual's title and a copyright-style
  phrase ("a copy of the").
- **Read by hand, with the manual open:**
  - I860 dispatch (`Instructions.swift` against `decode_tbl`, `core_esc_decode_tbl`,
    `fp_decode_tbl`): Previous has three function-pointer tables of 64, 8 and 128 entries
    named after the mnemonics; MacXT routes by opcode bit fields with nested switches and a
    quiet lane. The opcode map is Appendix B's.
  - I860 dual operations (`DualOperations.swift` against `src_opers[]` and
    `insn_dualop`): the sixteen rows are Table 6-2 of the manual; both agree with it row by
    row because it is the hardware's data path (checked line by line against the manual's
    table). The code that uses them differs: MacXT reads a snapshot of every stage first and
    routes by port; Previous reads the stages while it writes.
  - I860 address translation, `ld.c` of `fir`, `fix`, `lock`/`unlock`, `intovr`: Previous
    leaves `lock` and `unlock` unimplemented (FIXME), writes zero for the pipelined `fix` ("FIXME:
    pipelined not functional yet") and ignores a source equal to the destination of an
    autoincrement. MacXT implements all three; none of Previous's gaps is reproduced.
  - DSP interrupts (`Interrupts.swift` against `dsp_postexecute_interrupts`): Previous makes a
    long interrupt of a `JMP` as well as of a `JSR` in the vector pair; MacXT follows the
    manual (`JSR` only). Different structure (a requester enumeration and an arbitration
    function against a pipeline counter and a state machine).
  - DSP accumulator and addressing (`Accumulator.swift`, `Addressing.swift` against
    `dsp_ccr_update_e_u_n_z`, `dsp_add56` ..., `dsp_update_rn*`, `dsp_calc_ea`, `dsp_calc_cc`),
    read by a second reader with the manual open: 0 overlaps that the manual does not
    dictate in the accumulator; in the addressing two weak ones, both behaviours the manual
    calls unpredictable (a reserved modifier leaves Rn unchanged; |Nn| > M does nothing).
  - DSP data ROM (`Host.swift`, `DataROM`): the companding and sine tables are computed from the
    µ-law and A-law definitions and sin(); Previous holds literal 256-entry tables.
  - Condition codes, cycle counts and the addressing-mode order are the manuals'.
- **Read afterwards, with the manual open (same day):**
  - I860 multiplier and adder (`FloatingPointMultiplier.swift`, `FloatingPointAdder.swift`
    against `insn_fmul`, `insn_fmlow`, `insn_fadd_sub`, `insn_famov`, `insn_ftrunc`, `insn_fix`):
    the bypass of a source equal to `fdest` is the manual's (PRM 5124); `fmlow` follows the manual's
    bit 53 (the product's top bit), where Previous puts the XOR of the signs; Previous's pipelined `fix`
    and `ftrunc` write zeros ("FIXME"), MacXT's work.
  - **One rule found that was Previous's and not the manual's, and fixed** (I860 `c7ba7f0`):
    `frcp` and `frsqr` cut the operand and the quotient to their top 20 (double) or 17 (single)
    bits, as Previous does with the masks `0xfffff000...` and `0xffff8000`. The manual says only
    "1 / fsrc2 with maximum mantissa error < 2^-7"; they now return the correctly rounded
    value, which is inside that bound.
  - I860 graphics unit (`GraphicsInstructions.swift` against `insn_faddp`, `insn_faddz`,
    `insn_fzchk`, `insn_form`): the MERGE shifts (8, 6, 8, 16 bits) and masks are Table 6-3 of the
    manual (Table 6-3 and the text after it); the code is written with one lane-blending function where Previous
    has four hand-written masks.
  - The dual-operation table: **nothing to do.** The sixteen rows are the hardware's data paths
    (Table 6-2); any correct emulator has them. `Tests/DualRoutingTests.swift` in the I860
    repository checks all sixteen rows against a separate transcription of the table, so the
    claim does not rest on this reading.
  - DSP `DIV`, `NORM`, `Tcc`, bootstrap start (`$E000`, R1 = `$C000`), the four-instruction
    gap between interrupts (UM 14180) and the constants `$84`-`$8C`, `$C7`: all the manual's
    encodings and values.
  - An automated cross-list of every number of 64 or more in the DSP sources against Previous's
    DSP files found only those (opcode values, `$C000`, `$E000`, `$FFFF00`).
  - I860 trace compiler: 8-token windows with numbers kept against Previous: only `x && y != 0
    && z == y`-shaped fragments (the bypass test), nothing else.
- **Then the rest, also read with the manual or NeXT's documents open:**
  - DSP parallel moves (`ParallelMoves.swift` against `dsp_pm_0` to `dsp_pm_8`, `dsp_pm_read_accu24`):
    the forms and their field positions are Motorola's encoding tables (Previous's own comments
    copy them from the same pages); the order "read sources, run the ALU byte, write destinations"
    is the manual's. The code differs: MacXT decodes each word once into a `SingleMove`,
    `ClassOneMove` or `DualMove` value that the Score caches; Previous re-derives the fields in
    each routine and tracks an `agu_move_indirect_instr` flag that MacXT does not have.
  - DSP memory (`Memory.swift` against `read_memory`, `write_memory_raw`): the on-chip spaces,
    the data ROM window at $100 behind OMR DE, the peripheral block at $FFC0 and the host
    registers' behaviour are the manual's. **One shared choice found:** the external memory's two
    images (A15 high splits X and Y into half banks, X above Y). It is also Previous's
    `address &= (DSP_RAMSIZE>>1) - 1` code, but it is NeXT's own board layout (NeXT Developer
    documentation, Appendix E "Details of the DSP", Memory Map: image 1 all spaces in one memory,
    image 2 X and Y in separate 4K banks with P overlaying both), so any emulator of the board
    has it; the comment now cites NeXT (DSP `Memory.swift`). Previous's literal ROM tables are
    not in MacXT, which computes them.
  - Previous's `dsp.c` against `DSPBoard.swift`: it is Hatari glue for the host side
    (HREQ and TXD interrupts, a DMA counter that steps `4 - dma_mode` bytes, memory enable,
    run loop with `save_cycles`); MacXT's board was re-derived from NeXT's kernel and
    the host interface chapter (table above) and moves bytes by a different rule (a microsecond
    of DSP, then bytes while the port asks, at most eight). Names and structure differ.
  - ARM64 emission (`ARM64Assembler.swift`, I860 `TraceCompiler.swift`, DSP `PhraseCompiler.swift`):
    Previous has no native-code generator (a search of its tree for AArch64, ARM64, JIT and
    code-generation terms finds nothing), so there is nothing to copy from. The encodings are the
    Arm Architecture Reference Manual's, which the files cite; `ARM64Assembler.swift` says it was
    ported from BeigeBox's PowerPC compiler, which is the same author's repository.
- **Not compared line by line** (said once): the bodies of 78,000 lines are not each paired with a
  Previous counterpart; where one exists the files above were read, elsewhere the automated results
  stand.
- **Memory map** (`BusMemory.swift`, `NeXTBus.swift`, against `memory.c`): ranges are
  NetBSD's `cpu.h`, which Previous's constants repeat; the mirror at `$02100000`, the undecoded
  block at `$02200000` and the video windows follow the ROM's addressing; the bus-error rules were
  measured. Left as it is.

## Not compared side by side

- The rest of the I860 and DSP packages, which are separate repositories: after the automated
  checks (shared files, names, comments, strings, number tables, token structure) only the
  readings above were made. An identifier search was run on 19 December 2026 (after the
  stepping change), against the whole of Previous's `src/dimension` (r1870 mirror): I860's `Sources/`
  against it, 10-token windows with identifiers abstracted and numbers kept: 0 shared windows;
  identifiers of seven characters or more shared: 49, all ordinary English or ISA words
  (`address`, `register`, `multiplier`, `dirbase`, `pipelined` ...); five-word comment runs shared
  with I860's `Sources/` and `Documentation/`: 27, all in Documentation quoting Intel's manual (Appendix A's
  carry rules, section 4.2.5's `DTB:DIR:00` walk, the ld.c/fir rule, the pixel-mask shift) or the one
  sentence `return true default return false`, which is code shape.
- Anything before 10 December 2026, which is not in this repository's history.

## Sources found on the way

- NeXT's appendix "System Test Error Codes" (system administration documentation on the
  NeXTSTEP 3.3 disk) says what each step of the ROM's power-on test checks, device by device:
  FPU, SCC, SCSI, Ethernet, the optical block test, clock, the two-bit graphics functions,
  system timer, event counter, sound out. With the ROM's code for a test it is a first-party
  description of what that device must do.
- NetBSD's `next68k/nextrom.h` names the ROM monitor's fields and the machine types.
- NCR's *53C90A, 53C90B Advanced SCSI Controller* data manual (1991 printing, from the
  bitsavers collection): registers, commands, interrupts and sequence steps of the SCSI chip.
- NetBSD's `dev/ic/ncr53c9xreg.h` and next68k `dev/espreg.h`: the chip's register and command
  numbers, and the bits of the two registers NeXT put beside it.
- Intel's *82077SL CHMOS Single-Chip Floppy Disk Controller* data sheet (290410-001, May 1991):
  registers, resets, commands and status bytes of the floppy controller.
- NeXT's `bsd/dev/fd_extern.h` on the OPENSTEP 4.2 Developer disk: the media codes the board's
  floppy register gives (`FD_MID_...`).
- NeXT's `struct nvram_info`, in the debugging symbols of two programs on the NeXTSTEP 3.3
  disk: every field of the ROM's NVRAM with its bit position and width.
- The ROM's own `p` command: it names each setting kept in NVRAM and shows how it stands, so a
  machine started with one bit set tells what the bit is.
- A blank clock chip: the ROM tests it and writes its own defaults, the board's memory code
  among them.
- The SCSI-2 standard's text (clauses 7, 8, 9 and 14), kept as web pages at Johannes Gutenberg
  University Mainz: commands, mode parameters and pages for disks and CD-ROM drives.
- NeXT's `scsimodes(8)` and `disk(8)` manual pages and `/etc/disktab` (NeXTSTEP 3.3 disk), and
  `scsi_commands.h` and `bsd/dev/disk_label.h` (NeXTSTEP 3.3 Developer disc): which mode pages
  NeXT's programs ask for, the fields they read, and the label they make from them.
- A device that refuses a command: what the guest's driver then assumes is NeXT's own default
  (so found: the geometry of a disk that reports none).
- NeXT's *NextBus Interface Chip Specification* (1990, 142 pages; from the NeXTBus-Dev-Board
  repository on GitHub, also at nextcomputers.org): the NBIC's registers, a board's two address
  ranges, the ID, Interrupt and Interrupt Mask registers in the last bytes of the slot space.
  It also describes the CPU board's own chip.
- The NeXTbus chapter of NeXT's *Writing Loadable Kernel Servers* and `architecture/nbicreg.h`
  (NeXTSTEP 3.3 Developer disc): the same registers from a driver's side, with example code.
- NeXT's `m68k/intr.h` (1991) and its `m68k/dev` video header (1989), on the NeXTSTEP 3.3
  Developer disc: every interrupt bit with its level and position; the row lengths of the
  displays, the video DMA's retrace limit ($EA), the NeXTstation Color's command bits.
- The ROM monitor's `s` command: both ROMs hold tables naming every field of SCR1, SCR2,
  the interrupt status and the mask, with bit position and width (a format string after each
  register's name; a byte with $80 set starts a field, $C0 one with a width byte). Started
  with an empty boot command the ROM stops at `NeXT>`; `s` then shows the registers decoded.
  The ROM's banner ("CPU MC68040 25 MHz, memory 100 nS", "Backplane slot #0") decodes SCR1
  and the slot ID register the same way.
- The ROM's code for a power-on test, found from the address of the device it tests
  (`m68k-elf-objdump` of the ROM): for the event counter it shows the byte order, the mask
  and the tolerances.
- Fujitsu's *MB8795B Ethernet Data Link Controller* data sheet, in Fujitsu's 1987 data book
  of 8/16-bit microprocessors and peripherals (from page 5-22): the sixteen registers bit
  by bit, the address match modes, the LBC pin.
- NetBSD's next68k Ethernet driver (`dev/mb8795.c`, `mb8795reg.h`, `if_xe.c`): the CRC bytes
  that come with a frame, and what the driver writes on a turbo board (`MB8795_TXMODE_TURBO1`,
  `TURBOSTART`, the receive mode with `MB8795_RXMODE_TEST`).
- A ROM that serves two kinds of board: Rev 3.3 v74 tests one field (313 for machine types 0
  to 3) wherever the MB8795B boards and the turbo boards must be handled differently, so its
  network code shows both controllers side by side, branch by branch.
- A read through a routine that survives a bus error (the ROM installs a handler, reads, and
  answers whether the read came back): where the ROM uses one, the board may not answer, and
  what the ROM does next says what that means. The ROMs address the devices at `$021xxxxx`;
  search the image for that form of an address.
- The ROM's messages and the *System Test Error Codes*: a run with one rule taken out ends
  with a code ("Error code 74", "76") that names what the rule was for.
- NeXT's kernel with its symbols: `/sdmach` on the NeXTSTEP 3.3 disk is a Mach-O file whose
  symbol table names 3,856 routines and variables. Disassembled with those names it is NeXT's
  own account of each device: `mon_send` and `mon_csr_and`/`mon_csr_or` for the monitor's
  registers (and `lpr_send`, the same code for the printer's at `$0200F000`), `km_send`,
  `evintr`, `nmi`, `km_reset`, the `snd_device_` routines, and likewise `adb_…`, `np_…`
  (printer), `dsp_dev_…`. The kernel tests `dma_chip` against 313 wherever the boards that are
  not turbo differ from the turbo ones, as the ROM does.
- A system made to use a device without a hand at the mouse: a line added to
  `/etc/rc.local` at the single-user shell (root is writable there) runs commands a minute
  after the next start — `sndplay` of compressed, mu-law and mono sounds sends them through
  the DSP, `sndrecord -d` puts the driver into its simple DMA protocol.
- NeXT's own DSP programs (`/usr/lib/sound/*.snd`, DSP core images): which interrupt vectors
  they fill says what the board is expected to do to the DSP.
- A message of the kernel can settle a rule by itself: "Attempt to use broken 32-bit unpacked
  DSP DMA", printed on the boards with the older DMA chip.
- NetBSD's `next68k/dev/clockreg.h` and `next68k/next68k/clock.c`: the system timer's three
  registers and its two control bits by name. The header also carries NeXT's `struct scr2`
  field by field.
- NeXT's code where the ROM and the kernel share it: the ADB routines of the Rev 3.3 ROM and
  of the kernel are the same source, so the kernel's symbols name the ROM's routines.
- A device a board has but nothing is plugged into (printer, ADB): the driver's own probe and
  power-on sequence says what the bare interface must show — which bits it waits on, and that
  it gives up cleanly when nothing answers.
- NeXT's loadable kernel servers (`/usr/lib/kern_loader/*/*_reloc`): relocatable files with
  symbols; the external routine a call goes to is named by its relocation entry. The sound
  driver (`Audio/audio_reloc`) shows how sound out is started, primed and stopped.
- NeXT's documentation on the Developer disc, searched as text in the image: the keyboard's
  reserved key combinations (Command-Command-~, Command-~ with the right key,
  Command-Alternate-*), `SNDSetVolume()` ("an integer between 1 and 43"), `SNDSetMute()`,
  `SNDSetFilter()`, the sampling rates "directly supported in hardware", the attenuation's
  range of 84 dB.
- NetBSD's `next68k/dev/nextkbd.c`: the interrupt and data flags of the status byte and the
  bits of a key word.
- A NeXT driver's code: `ND_MachDriver_reloc` is 22 KB of 68k code with its messages in clear;
  `m68k-elf-objdump` of its text shows what it maps, what it compares the ID with and how it
  resets the board. The system log (`/private/adm/messages` on the disk image, read with
  `boot/harness/ufs.py`) carries what the driver reports of the board after each run.

- Zilog's *Z8030 Z-BUS SCC, Z8530 SCC Serial Communications Controller Technical Manual*
  (00-2057-03, September 1986, from the bitsavers collection): what clears each interrupt
  pending bit, the vector's status encoding, RR2 and RR3.
- NetBSD's `sys/dev/ic/bt463reg.h`: the Bt463's host ports, register addresses and cycles.
- Motorola's *M68000 Family Programmer's Reference Manual* (1992), *MC68881/MC68882 Floating-
  Point Coprocessor User's Manual* (first edition, 1987), *MC68030 User's Manual* (third
  edition, 1990) and *MC68040 User's Manual* (1993), from the bitsavers collection or the
  Internet Archive's copy of it: the floating-point conditional tests, FDBcc, the idle state
  frame and its BIU flags, the bus fault frame and its special status word, the 68040's
  address error frame.
- RFC 2132: the option numbers whose order the DHCP replies follow.
- Motorola's data sheet for the MC68HC68T1 (order number MC68HC68T1/D, Rev 2, 1996; found at a
  parts dealer's site, asterontech.com, where NXP and bitsavers had not had it on 19 December)
  and Renesas's sheet for the part it sells under the same number (CDP68HC68T1, FN1547): every
  register of the clock chip.
- NetBSD's `next68k/include/cpu.h`, lines 163 to 171: NeXT's names and notes for the eight
  addresses of the memory-write functions.
- The symbol table of NeXT's WindowServer (`/usr/lib/NextStep/WindowServer` on the NeXTSTEP 3.3
  disk, 5,328 names): where the hardware of one board does a thing and the others lack it, the
  WindowServer does it in software under a name that says so (`_WF1ConLine` … `_WF4PatLine` for
  the memory-write functions). A routine that works on 32 bits at once can be written out and
  run over every input to get its table.
- BYTE, November 1988, "The NeXT Computer" (T. Thompson and N. Baran; a scan is at
  archive.org as `byte-1988-11-next`): the optical chip's two 1296-byte buffers, the display's
  68.3 Hz.
- A scratch build that counts accesses to a range of addresses says whether a rule is used at
  all before anyone asks what it should be: the memory-write functions are not, by either system.
- Where NeXT's kernel serves two chips, it writes each its own byte for the same request, one
  after the other: `_encontrol` and `_eninit` are in that way a table of the turbo Ethernet
  controller's receive modes against the MB8795B's, which has a data sheet.
- The guest's own counters: `netstat -s` in NEXTSTEP counts every packet its IP layer found too
  short. A count that is not 0 on a quiet network is a frame the emulator handed over wrongly,
  which no picture and no count of frames shows.

## How to re-derive a rule

1. Log every guest access to the register, on each board and both systems, with the ROM's
   self-test and with the network on where it matters.
2. Run with the rule left out or one bit changed; compare registers and picture at a fixed
   instruction count, and the service the guest gets.
3. Keep what the guest needs, in MacXT's own form; drop what it does not look at.
4. Write the measurement into the module's specification beside the rule, and say what remains
   an assumption.
