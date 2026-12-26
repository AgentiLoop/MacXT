# NeXTDMA — Behavioural Specification (re-derived December 2026)

Subject: the module `NeXTDMA` of `Packages/MacXTBoard`: the DMA controller of NeXT's boards,
twelve channels that move bytes between main memory and the board's devices.

No manual for the chip is held. This document replaces the specification that was taken from
the earlier code. Its rules come from:

- **[cpu.h]** NetBSD's `sys/arch/next68k/include/cpu.h`: the address of each channel's CSR
  (`NEXT_P_SCSI_CSR` … `NEXT_P_M2R_CSR`) and the bit of each channel's interrupt
  (`NEXT_I_ENETX_DMA` … `NEXT_I_R2M_DMA`, and `NEXT_I_VIDEO`).
- **[dma.h]** NetBSD's `dev/nextdmareg.h`, which carries NeXT's `nextdev/dma.h`: the
  channel's registers as `struct dma_dev` (CSR; $3FEC bytes on; saved next, limit, start,
  stop; next, limit, start, stop; $1F0 bytes on; the next register "that inits dma
  buffering"), the bits of the CSR as read and as written, and NeXT's two alignment rules:
  "initial buffer must be on long", "DMA must end on quad longword".
- **[kernel]** NeXT's kernel, `/sdmach` on the NeXTSTEP 3.3 disk, read under the names of its
  own symbol table: `dma_init` (writes RESET), `dma_list` (puts the start of every buffer on a
  quad longword, copying an unaligned head and tail through a buffer of its own), `dma_start`
  (on the older chip, `_dma_chip` = 313: RESET with the direction, then next through the
  register that sets up the buffer when the transfer asks for it, limit, start and stop, the
  saved copies for the Ethernet channels, then SETENABLE; on the turbo chip RESET and INITBUF
  together and next at its own register), `dma_abort` and `dma_intr` (which read the CSR
  masked with $1B000000 and know four states: $01000000 and $03000000 still running,
  $09000000 a channel that went on with start and stop, $0A000000 or $1A000000 a channel found
  stopped with COMPLETE after CLRCOMPLETE was written). The SCSI driver's interrupt routine
  ($04089D8C): after a read it writes the flush bit to the SCSI chip's DMA control register
  eight times on the older chip, once on the turbo boards.
- **[NetBSD]** NetBSD's `dev/nextdma.c` (the end-of-packet bit $80000000 of the Ethernet
  transmit limit, and 15 added to the limit on the older chip) and `dev/esp.c` (the flush:
  `ESPDCTL_FLUSH` written until the channel completes).
- **[measured]** Part 4.

A rule none of them settles is **[assumed]** and says what was assumed. (Looked for again on
24 December 2026: nothing beyond the sources above was found for the four so marked, in 3.1,
3.3, 3.6 and 3.7. Each concerns what no guest was seen to do or to depend on. MacXT2, read the
same day (`DMAChannel.swift`, `NeXTMotherboard+DMA.swift`, `NeXTMotherboard+DeviceRegisters.swift`),
gives no source for any of the four either. It has three of them as here: saved copies for the two
Ethernet channels only, the live registers answering elsewhere; any address with no memory behind
it stops a channel with the bus error and complete bits; the direction bit is not looked at when
the optical channel moves. The fourth it has otherwise: an Ethernet transmit limit that lies
before next sends nothing and completes the channel without a bus error. That stays as it is
here.)

---

## Part 1 — What the module is

| File | Responsibility |
|---|---|
| `Sources/NeXTDMA/DMA.swift` | The value type `DMAController`: the channels, where their registers lie, reading and writing them. |
| `Sources/NeXTDMA/Transfers.swift` | The data paths, one extension for each device. |
| `Sources/NeXTDMA/ControlStatus.swift` | `ControlStatus`, the CSR as read, and `Orders`, the CSR as written. |
| `Sources/NeXTDMA/ChannelState.swift` | `ChannelState`: a channel's CSR and its address registers as pairs, `Leg`; the end of a buffer. |
| `Sources/NeXTDMA/Quadword.swift` | `Quadword`: the quad longword the SCSI channel holds between the device and memory. |
| `Sources/NeXTDMA/MemoryPort.swift` | `MemoryPort`: the way into main memory, through the banks, and what was written (3.8). |
| `Sources/NeXTDMA/RAMBanks.swift` | `RAMBanks`: the banks fitted in the four windows of main memory. |
| `Tests/NeXTDMATests` | Part 5. |

The module depends on `Intel82077`, `MB8795Ethernet` (MacXTChips), `NeXTKMS` and
`NeXTOpticalController` for the protocols it serves: `FloppyDMA`, `EthernetDMA`,
`SoundOutputDMA`, `OpticalDMA`.

---

## Part 2 — Interface

| Member | Meaning |
|---|---|
| `enum Channel` | The twelve channels by NetBSD's names; the raw value is the bit of the channel's interrupt **[cpu.h]**: `ethernetTransmit` 28, `ethernetReceive` 27, `scsi` 26, `disk` 25, `printer` 24, `soundOut` 23, `soundIn` 22, `scc` 21, `dsp` 20, `memoryToRegister` 19, `registerToMemory` 18, `video` 5 (the video interrupt). `interrupt` is that bit; `csr` the CSR's address less $02000000. |
| `enum Pointer` | `next`, `limit`, `start`, `stop`. |
| `enum Register` | `csr`, `current(Pointer)`, `saved(Pointer)`, `nextInitbuf`. |
| `enum Unsupported` | `memoryToMemory`: where the module stops instead of guessing. |
| `static ramBase` | $04000000: main memory, the only memory a channel reaches. |
| `turbo` | The turbo boards' chip (its INITBUF bit; the flush). |
| `ethernetStarted` | Set by every CSR write to an Ethernet channel; the machine clears it when it looks. |
| `register(at:)`, `longRead`, `writeLong`, `reset()` | 3.1–3.3. |
| `scsiReceive`, `scsiSend`, `scsiFlush`, `scsiIdle`, `floppyToMemory`, `floppyFromMemory` | 3.5. |
| `ethernetTransmit`, `ethernetReceive`, `txFault`, `receiveChannelAwaitsItsDriver`, `rxLimit` | 3.6. |
| `soundOut`, `dspReady`, `dspByte`, `sccTransmitReady`, `sccTransmitByte`, `videoRetrace`, `opticalBytes`, `opticalStore` | 3.7. |
| `ramBanks`, `soundBytes(in:ram:)` | MacXT's own: the banks fitted, nil for flat memory; the bytes of a range `soundOut` gave (3.8). |
| `memoryStores`, `takeStoredSpan()` | MacXT's own: how often and where the channels wrote main memory, for the CPU's caches of it. |

`interrupts` is the board's interrupt status word.

---

## Part 3 — Behaviour

### 3.1 Registers

The CSR of each channel is at $02000000 plus the offset cpu.h gives (SCSI $010, sound out
$040, disk $050, sound in $080, printer $090, SCC $0C0, DSP $0D0, Ethernet transmit $110,
Ethernet receive $150, video $180, R2M $1C0, M2R $1D0) **[cpu.h]**. Following `struct
dma_dev` **[dma.h]**, the channel whose CSR is at offset c has next, limit, start and stop at
$02004000 + c, their saved copies in the 16 bytes before, and the next register that sets up
the buffer at $02004200 + c. Where a channel's saved copies would lie on the address registers
of the channel 16 bytes below it (disk, printer, DSP, M2R), the address registers answer
**[assumed: no guest uses those saved copies; Part 4]**. Only longs at long addresses are
registers; any other address in the range is none of the module's. Bit 12 of the address is
not ignored **[measured: no guest uses an address with it]**.

Reads give the register; `nextInitbuf` reads next. Writes set it; `nextInitbuf` sets next,
and on the SCSI channel empties its line (3.5).

### 3.2 The CSR

Read: ENABLE $01000000, SUPDATE $02000000 (single update: start and stop are to follow),
READ $04000000 (the channel goes to memory), COMPLETE $08000000, BUSEXC $10000000 **[dma.h]**.

A write does, in this order **[dma.h]**: RESET ($00100000) clears COMPLETE, SUPDATE,
ENABLE and BUSEXC; SETSUPDATE ($00020000) sets SUPDATE; SETENABLE ($00010000) sets ENABLE; CLRCOMPLETE
($00080000) clears COMPLETE if the channel is now enabled ("clear complete conditional": on
a stopped channel it stays, which is the state NeXT's `dma_intr` looks for **[kernel]**; that
this holds on the older chip is measured, Part 4); READ := SETREAD ($00040000), on every write
(SETWRITE is no bit). INITBUF ($00200000 on the older chip, $00800000 on the turbo boards'
**[dma.h]**) empties the SCSI channel's line.

The channel's interrupt bit follows its COMPLETE bit after every change.

Enabling both memory channels on the older chip stops the machine (`memoryToMemory`): no guest
uses them **[measured]**.

`reset()`: every CSR 0, the address registers kept, the SCSI line emptied.

### 3.3 The end of a buffer

When next reaches limit the channel completes: COMPLETE; then if SUPDATE is set, next :=
start, limit := stop, SUPDATE cleared and the channel goes on (ENABLE stays: `dma_intr`'s
$09000000); otherwise ENABLE is cleared ($08000000) **[kernel]**. An address that is not main
memory stops the channel with BUSEXC and COMPLETE **[dma.h; kernel: `_dma_intr` takes a status with
both and without ENABLE ($1A000000), and with BUSEXC ends the list; assumed for which addresses:
none in main memory never happens, Part 4]**.

### 3.4 Alignment

A buffer may lie anywhere and is moved to its last byte [MacXT2]. NeXT's drivers begin a SCSI
buffer on a long and end it on a quad longword, and give Ethernet receive buffers on 16 bytes
**[dma.h; measured]**; the machine does not stop for one that is neither. (Until 24 December 2026
it did, and sound out cut its addresses to longs instead; a review had found those three
rules, and the zeros of the flush, to be the Previous emulator's.)

### 3.5 SCSI and floppy

The channel goes between the device and memory a quad longword at a time **[dma.h]**: its
line is the bytes from next to the next 16-byte boundary (or to the limit, if nearer).

- `scsiReceive` (one service, ENABLE and READ set): takes the chip's bytes until the line is
  full, then writes it at next and moves next on; then 3.3. Answers whether a line was written.
- `scsiSend` (one service, ENABLE set): with the bytes held all given out and next short of
  limit, reads the next line from memory and moves next on; gives the chip bytes for as long
  as it takes them; then 3.3.
- `scsiReceive(nextBytes:)` and `scsiSend(acceptBytes:)` are the same services for a device that
  moves up to sixteen bytes in one call [MacXT's own].
- `scsiFlush` (the chip's flush bit, going to memory): writes the bytes the line holds, a long at
  most on the older chip, all of them on the turbo boards; then 3.3. With nothing held, the
  channel stopped or going from memory it does nothing. Memory has what the device gave and no
  more, as in MacXT2, which stores each byte as it comes and has nothing to flush. NeXT's SCSI
  driver flushes eight times on the older chip and once on the turbo boards, and does not look at
  the channel in between **[kernel `$04089DE0`–`$04089E10`]**.
- `scsiIdle`: the channel stopped, or nothing held, not complete and short of its limit.
- `floppyToMemory`: whole lines while the controller has bytes and the channel room; a line
  not yet full waits for more. Then 3.3.
- `floppyFromMemory`: line after line while the controller takes the bytes; a line read is
  given out even after the channel stopped. Then 3.3.
- `floppyToMemory(nextBytes:)` and `floppyFromMemory(acceptBytes:)` are the same for up to sixteen
  bytes in one call [MacXT's own].

### 3.6 Ethernet

`ethernetTransmit` (channel enabled, else nil): the bytes from next to the limit less its
end-of-packet bit $80000000 **[NetBSD]** are appended to the frame; next := that end; the
buffer is done (3.3, whether or not next equals the limit as written). Answers whether the
limit had the end-of-packet bit. (On the older chip the limit lies 15 bytes after the data
**[NetBSD]**; the Ethernet module drops them.) A limit before next, or bytes not in main
memory: bus exception, false **[assumed]**. `txFault` is the channel's BUSEXC.

`ethernetReceive` (channel enabled): as many of the frame's remaining bytes as fit before
the limit go into memory at next; when the frame is all in, the saved limit holds the address
after its last byte; next := the end; the buffer is done (3.3). `receiveChannelAwaitsItsDriver`: ENABLE and COMPLETE.
`rxLimit`: the saved limit (the turbo kernels read it at $02004050; the machine answers
there). The evidence for this channel is in the earlier measurement kept below
("Ethernet receive: evidence").

On the turbo boards' chip, a channel that stops with the frame (it is not chained) leaves next
not at the frame's end but at the end of the quad longword the frame ended in: next := (end AND
NOT 15) + 16, so 16 further when the end lies on a boundary **[kernel]**. NEXTSTEP 3.3's
`_dma_intr` knows the two cases apart. For a channel that went on into a chained buffer (it reads
ENABLE and COMPLETE, $09000000) it takes the saved limit: the channel's own on the older chip,
the long at $02004050 on the turbo boards ($0407C832–$0407C864). For one found stopped it takes
next, and on the turbo boards, for the Ethernet receive channel, next plus the byte at the
controller's register 7 with its upper twenty-eight bits set: next − 16 + the four bits
($0407CB2E–$0407CB62). `_en_recv`, which the
kernel's debugger receives with and which never chains, does the same sum ($0409BBCA–$0409BBEE).
The four bits are the Ethernet module's (its specification, 3.6). (This rule was in the first
MacXT, without a source, and was taken out on 18 December 2026 because a start looked the same
without it. It is back with NeXT's code for it, and with what its absence did: "Ethernet
receive: evidence".)

### 3.7 Sound out, DSP, SCC, video, optical

- `soundOut(atMost:)`: as many whole frames (four bytes: 16-bit stereo) from next on as are asked for
  and left; next moves on; 3.3. Fewer than four bytes at the end are passed over. The buffer is
  done with its last bytes, as on the other channels, and the converter's underrun follows when
  they have been played [MacXT2]. (Until 24 December 2026 the whole buffer was handed over at once
  and completed when the next was asked for.)
- `soundIn`: bytes into the buffer, next moves on, 3.3; what is left goes on into the buffer the
  channel is chained to. Answers how many were taken.
- `dspByte`: one byte at next, either way; next moves on; 3.3. Answers whether it was the
  buffer's last. `dspReady`: enabled with next before limit.
- `sccTransmitByte`: the byte at next for the serial chip, the channel enabled and going from
  memory; next moves on; 3.3.
- `videoRetrace`: with the video channel's limit at $EA, COMPLETE and its interrupt; with any other
  nothing. $EA is RETRACE_LIMIT, "limit reg value to int @ retrace", of NeXT's
  `bsd/dev/m68k/video.h`, and MacXT2's condition. (Measured in December 2026: the ROM leaves the limit 0; NeXTSTEP 3.3 writes it once, $EA,
  then answers each retrace with RESET.)
- `opticalBytes` / `opticalStore`: up to the bytes asked for, from next to limit, out of or
  into main memory; next moves on; 3.3. The direction bit is not looked at **[assumed]**
  (NeXTOpticalController's CLEANROOM_SPEC.md, Part 4, is the evidence for this channel).

### 3.8 Main memory and its banks

Main memory is $04000000 up, as far as the array given reaches and no further than the four
windows of `ramBanks`. A run of addresses is copied in stretches: up to the end of the bank
fitted, where its mirror begins, and up to the end of the window. An empty bank drops what is
written and reads as `RAMBanks.emptyByte`. A line of the SCSI channel never crosses a mirror or
a window, which begin on megabytes.

`memoryStores` changes with every stretch written, and `takeStoredSpan` is the least span of
the array that holds them all; a transfer of no bytes is no store [MacXT's own].

#### Ethernet receive: evidence

NetBSD's `nextdmareg.h` gives the registers, the CSR bits and the 16-byte end alignment, and
its `nextdma.c` reads a finished transfer's end from the saved-limit register (on a turbo
board from $02004050, which the machine answers with the same value). What NeXT's own drivers
need beyond that was measured on MacXT itself (December 2026), logging every access to the
receive channel while NeXTSTEP 3.3 started with the network on (ROM 2.5 v66 and ROM 3.3 v74):
the non-turbo kernel reads, a frame, the CSR, the saved limit, and start and stop; the turbo
kernel reads the CSR. Without the saved limit no NetInfo call gets through: it is kept.

24 December 2026, after reading MacXT2's `NeXTMotherboard+DMA.swift`, which cites `_dma_intr`
and `_en_recv` for a stopped turbo channel (3.6): the kernel's code is as MacXT2 says. A scratch
build of MacXT that told chained frames from the others showed, in a start of NEXTSTEP 3.3 on the
NeXTcube Turbo with a network, one frame (346 bytes) that came to a channel not chained, and one
read of the controller's register 7 after it; `netstat -s` in that system then had "1 with size
smaller than minimum" under ip, on the NeXTstation Turbo Color as well. With next and register 7
as 3.6 has them the count is 0 on the four boards. The ROM's test and its start from the network
(Rev 3.3 v74, NeXTcube Turbo) end with the same picture as before.

---

## Part 4 — Evidence

Measured on MacXT (December 2026), logging every access to the DMA registers, every byte
the SCSI chip handed to or took from the channel, every flush, every sound buffer, and the
hard disk and floppy images after each run. 24 runs: the ROMs at their monitor on the four
boards; both ROMs booting from the network (`en`); NeXTSTEP 3.3 and OPENSTEP 4.2 to the
Workspace on the four boards; NeXTSTEP 3.3 reading the MacXT tools floppy (NeXTcube) and
OPENSTEP 4.2 likewise (turbo NeXTstation Color); a NeXTSTEP 3.3 disk that plays six sounds
after the Workspace comes up, on the four boards, and the OPENSTEP 4.2 one on two; NeXTSTEP
3.3 with a NeXTdimension board on the two cubes. Logs and scripts are in
`~/Documents/MacXT-provenance/evidence/dm`.

What the guests do:

- Registers used: the CSRs of SCSI, sound out, disk, sound in, printer, DSP, both Ethernet
  channels and video; next, limit, start and stop of SCSI, sound out and both Ethernet
  channels, next and limit of disk and DSP, limit and start of video ($02004184, $02004188);
  the saved next and limit
  of Ethernet transmit (written and read by the older chip's kernel and ROM, as `dma_start`
  does) and the saved limit of Ethernet receive; the next registers that set up the buffer of
  SCSI (older chip, every transfer: 43,892 times), DSP, Ethernet transmit and receive. No
  address with bit 12 set; no saved copy of disk, printer, DSP or M2R; the memory channels
  never.
- CSR writes seen (SCSI): $00100000, $00140000 and on the turbo boards $00900000, $00940000
  (RESET with the direction and INITBUF); $00030000, $00050000, $00070000 (start);
  $00080000, $000C0000 (CLRCOMPLETE on a running channel); $000A0000, $000E0000 (SETSUPDATE and
  CLRCOMPLETE, from `dma_intr`). On the older chip $000E0000 and $000A0000 were written 49
  times to a channel that had stopped, where COMPLETE stays.
- SCSI: 505 million bytes from the chip, 39 million to it. Every transfer began on a quad
  longword and ended on one. Flushes after a read: on the older chip a series of single-long
  flushes until the channel completes, on the turbo boards one, always with next on a line.
- Ethernet transmit: every buffer began on a quad longword; the limit had $80000000 on the
  older chip (and 15 bytes over: 1515 and 357 bytes for frames of 1500 and 342), never on the
  turbo boards; never bit 30. No bus exception on any channel.
- Sound out: buffers of 768 to 8192 bytes, chained; 3,908,096 bytes played.

Rules tried one at a time (the module written from the sources above, then one rule changed):

- **CLRCOMPLETE on a stopped channel.** Clearing COMPLETE there as well on the older chip:
  neither system comes up (NeXTSTEP 3.3 on the NeXTcube and NeXTstation Color, OPENSTEP 4.2
  on the NeXTcube: other pictures, the disk read stops after 2 million bytes). On the turbo
  boards, clearing it there gives the same picture as not clearing it; the counts of register
  accesses under OPENSTEP differ by a few (the kernel finds a stopped channel with COMPLETE 3
  times and restarts it), and one OPENSTEP disk differs in bytes written. The one rule from
  NeXT's header is kept for both chips.
- **READ in the CSR as read.** Left out, the same runs give the same pictures, disks and
  counts. It is shown, as the header names it a read bit.

Compared with the earlier module, final code, the 24 runs (`compare-final.txt` in the
evidence folder): the same picture pixel for pixel in every run, the NeXTdimension's screen
too, and the same 678,656 and 596,736 bytes of sound. In the 20 runs other than OPENSTEP on
the turbo boards, also the same hard disk and floppy images, the same bytes from and to the
SCSI chip, the same flushes and the same register accesses. In the four OPENSTEP runs on the
turbo boards, where the kernel restarts a channel it finds stopped with COMPLETE (above), the
register accesses differ by 12 to 256 writes and 2 to 660 reads; three end with the same disk
image, and the one that plays sounds on the turbo NeXTcube with a different one (0.15% fewer
bytes read by then).

---

## Part 5 — Tests

`Tests/NeXTDMATests/DMATests.swift`:

| Test | What it holds |
|---|---|
| `dmaRegistersLieWhereCpuHAndDmaDevPutThem` | Every channel's CSR, next, stop and buffer-setting next; saved copies where they lie; no bit-12 alias; the interrupt bits. |
| `dmaCSRCommandsDoWhatNextdmaregNames` | SETENABLE, SETSUPDATE, SETREAD and RESET; the buffer-setting next reads next. |
| `dmaClearCompleteOnlyOnARunningChannel` | `dma_intr`'s $0A000000 after SETSUPDATE and CLRCOMPLETE on a stopped channel; $09000000 and its clearing on one that went on. |
| `dmaSCSIReadInLinesAndTheOlderChipsFlush` | A read started as `dma_start` starts it, two lines, eight flushes. |
| `dmaTurboFlushWritesWhatTheLineHolds` | One flush on the turbo boards. |
| `dmaSCSIWriteGoesOnWithStartAndStop` | Lines from memory to the chip as it takes them, and the chain. |
| `dmaSCSIBufferMayLieAnywhere`, `dmaSoundOutBeginsAtNext` | Buffers that lie on no boundary. |
| `dmaFloppyLineWaitsForItsBytes` | Whole lines; a partial one waits. |
| `dmaEthernetTransmitTakesTheBufferAndItsEndOfPacket` | The end-of-packet bit; a bus exception outside memory. |
| `whereAReceivedFrameEndedIsWhereTheKernelLooksForIt` (`Tests/MacXTTests/EthernetTests.swift`, with the Ethernet module) | On the four boards, chained and not: the kernel's own sum gives the frame's end (3.6). |
| `dmaSoundOutGivesTheBufferAndCompletesItLater` | The whole buffer, completed at the next request, and the chain. |
| `dmaMemoryToMemoryOnTheOlderChipHalts` | Both memory channels on the older chip. |
| `dmaOpticalChannelMovesBytesWhileEnabled` | The optical channel. |

`Tests/NeXTDMATests/QuadwordTests.swift`: the line's order across the end of its ring, what is
given out and what is kept, zeros in a padded line; a transfer of no bytes is no store; a run
across a mirror, a window's end and an empty bank. `BankedDMATests.swift` and
`RAMBanksTests.swift`: every channel through small and empty banks.
`SCSIFaultRecoveryTests.swift`: a bus exception, RESET and a new transfer.

---

## Part 6 — Not modelled

Copies within memory (R2M with M2R), the printer's channel, SCC receive, any
memory but main memory, the chip's timing on the bus.
