# DSP emulation

## Status

MacXT emulates the Motorola DSP56001 of the NeXT boards with the DSP56003 package, in its DSP56001 compatibility mode: `launch(chipMode:)`, not
`launchNative`. In that mode the bootstrap from the host is mode 1 and ends at 512 words or
at HF0, program memory is internal below P:$200 and the board's external memory from there
up, the X data ROM holds the companding tables, and X and Y have separate halves of the
external memory above $8000. The package's README says what it does not implement.

`--dsp56003` (off by default, for this run only) starts the chip with `launchNative` instead:
4608 words of internal program memory, the arctangent table in the X data ROM, and the
bootstrap from the host as mode 5. The board's X and Y halves above $8000 stay, because they
are wiring outside the chip; without them NeXT's programs crash. With NeXTSTEP 3.3 on all four
boards, `sndcompress`, the 16-bit system sounds and Music Kit notes gave the same results as
the DSP56001. 8-bit mu-law sounds come out wrong: NeXT's decoder reads the DSP56001's mu-law
table, which a DSP56003 does not have.

The DSP is not the sound output. Sound out on these machines goes through the board's
sound-out DMA (`soundOutMicrosecond` in `BoardRegisters.swift`), with no part for the DSP.
The DSP56001 is a general-purpose signal processor that runs programs the host loads
through its host port: on NeXT machines that meant Music Kit synthesis and sound
processing, array processing (FFTs, filters, vector arithmetic) and hardware on its serial
port. A normal NeXTSTEP session leaves it idle; a profile of a NeXTSTEP 3.3 boot shows no
time in it (`COPROCESSOR_OVERHAUL.md`, "Step 1 result").

- **The processor** is the [DSP56003](https://github.com/AgentiLoop/DSP56003) package
  (MIT). The rest of this item, and the comparison below, describe the DSP package it
  replaced, which was written from Motorola's
  documentation of the chip — the DSP56000/DSP56001 User's Manual (1990), the DSP56000
  Family Manual (1995) for the instruction descriptions, and the DSP56001 data sheet
  (1991) for the bootstrap mode and the data ROMs; the comments cite them by section.
  It has the instruction set with its parallel moves and the data ALU's 56-bit
  arithmetic, convergent rounding, scaling and limiting; the address generation unit
  with linear, modulo and reverse-carry arithmetic; the program controller with the
  system stack, hardware DO loops (detected at the fetch of the word at LA, as on the
  chip), REP, and fast and long interrupts arbitrated by priority level and the fixed
  order within a level; the internal X, Y and P memories, the data ROMs behind the DE
  bit, and the external memory when the board enables it (8192 words, the "DSP private
  RAM" of NeXT's "Details of the DSP"); the peripheral registers; and the host interface
  with its two register banks, host commands, the INIT command and the DMA modes. Mode
  1 loads the program the way the bootstrap ROM does (the data sheet's Appendix A)
  without executing the ROM. Not modelled: the SSI and SCI beyond their registers, port
  A timing, WAIT and STOP (they run on as NOP), and the trace mode's pipeline flush.
- **The board's side** is `Packages/MacXTBoard/NeXTDSP/Sources/NeXTDSP/DSPBoard.swift`
  (specified in that module's `CLEANROOM_SPEC.md`), with MacXTMachine's `BoardRegisters.swift`
  decoding the addresses and `DMA.swift` the channel: the host port's eight byte
  registers at `$02008000` (NetBSD `next68k/include/cpu.h`, `NEXT_P_DSP`); reset,
  the mode pins and the memory switch through SCR2; the host request and the DSP's TXD
  pin as its interrupt to the CPU at level 4 (NeXT's `I_DSP`); and the DSP DMA channel
  at `$020000D0` (`NEXT_P_DSP_CSR`), which moves the host port's data registers to and
  from main memory a byte at a time as the chip's DMA modes count them (User's Manual,
  section 10). The DSP runs as many clocks for each microsecond of device time as the
  board's clock has megahertz while it is out of reset. The external memory's two images
  follow NeXT's "Details of the DSP" (General Reference, Appendix E). What the board adds
  to the chip was re-derived in December 2026 from NeXT's own: the ROM monitor's names
  for the SCR2 bits, the routines of NeXT's kernel that reset the DSP, enable its
  interrupt and start its DMA, and NeXT's documentation of the unpacked ("32-bit") DMA
  mode, which the kernel itself calls broken on the boards that are not turbo and which
  is refused there. The module's specification has the evidence; NeXTSTEP and OPENSTEP
  playing sounds through the DSP on the four boards are the check.
- **Faults:** an instruction the package does not implement stops the DSP. `DSPBoard.fault`
  keeps the reason, the address and the instruction until the machine's reset, and the
  Mac's log has it under the subsystem `com.agentiloop.MacXT`, category `DSP`.
- **Tests:** the replaced DSP package's own tests (the host loader and an echo, the
  host request, a multiply-accumulate loop, a host command, address wrapping and the
  memory images, the state after reset, a subroutine call as the last word of a DO
  loop, and the manuals' worked examples: MACR, DIV, NORM, modulo and reverse-carry
  addressing, the data ROMs) and `Tests/MacXTTests/DSPHostPortTests.swift` (reset
  values, the 68040 mirror, a program run through the bus, DMA to memory, the unpacked
  DMA layout, the SCR2 bits).

The processor was checked with randomized programs and host traffic, and on NeXTSTEP
itself: the four boots of
`I860BootMatrixTests.swift` pass, and DarkForest launches, finishes sizing, and
produces byte-for-byte the same 103,404 sound samples. Where the two disagree, the
manual was followed:

- a hardware reset sets the SR's interrupt mask (UM 8.3; the port left it clear);
- A2 and B2 read sign extended (FM 6.3.2.1);
- a limited accumulator takes the sign of the accumulator, not of its scaled value,
  and scaling up an accumulator whose extension is in use limits (UM 4.1.5);
- the HSR shows the DMA bit, and TRDY follows an INIT at once (UM 10.2.2.2, 10.2.3.4);
- reverse-carry addressing is defined for any offset (UM 5.3.2.3);
- BCHG/BCLR/BSET on the SR change only the named bit (FM A.7);
- ADDR and SUBR take C from the addition, not from the bit the shift drops;
- an address register written by MOVEM or an L: move, like one written by the other
  moves, is seen by the address generator one instruction later (FM A.9.6);
- undefined operation codes take the illegal instruction interrupt (UM 8.2.1.2) instead
  of stalling; the Tcc, JMP and JSR encodings require their reserved bits clear.

### DarkForest sound

DarkForest's three sounds (Done, Forest, RipButton) are method-2 ATC and ship with a
zero in every frame's length byte. Direct extraction from the installation `user.iso`
gives the same bytes, so this is how the resources are, not a DMA truncation.

NeXT's DSP decoder (SoundKit `atd_dsp/atd_spec.asm`, `process_spectrum`, in Apple's
Darwin 0.1 sources) reads each frame's first word, (byte count, exponent), ends the
sound when the word is $FF or less, and otherwise keeps only the exponent: it reads the
rest of the frame by its exponents and presence bits and never uses the count. A zero
count is its end-of-stream marker. The installed decoder does the same at P:$0140
(compare with $FF) and P:$0141 (branch). So with these files it plays nothing: an
unmodified disk gave 17,780 output samples, all zero, at 1366 million CPU instructions
with `failure=none`.

**Machine > ATC Sound Fix** (on by default; `--no-atc-fix` turns it off) is by Todd
Bruss and is MacXT's own work. It is a
compatibility filter, not hardware, in `Sources/MacXT/ATCFrameCounts.swift`. On the
DSP's DMA channel from memory, in 16-bit word mode, it watches for a stream that begins
after a DSP start or reset with a mono ATC sound header (format 19, method 2). Inside
that sound's data it follows the frames by their sizes (54 bytes plus one 4-bit
mantissa per presence bit, rounded up to a word; 2 bytes for exponent 16), and a frame
whose count is zero reaches the DSP with $FF there. It changes nothing else: not a
count that is present, not the zeros after the data that end the stream, not memory or
the disk. At the first frame that does not fit the format, a count that disagrees with
the frame's size, or an exponent above 16, it stops until the DSP is started again.
`Tests/MacXTTests/ATCFrameCountsTests.swift` covers it with synthetic streams.

Result with the fix on and an untouched copied disk (`/tmp/macxt-df-filter/run.log`):
launching DarkForest gave 34,164 samples, 33,032 nonzero, peak 4586; `sndplay` of Forest
and RipButton brought the total to 968,052 samples, peak 9010; the output is
byte-for-byte the same as with the repaired disk below, although the filter gives the
DSP $FF where the repair writes the true sizes, which agrees with the decoder ignoring
the count. `sndplay /NextApps/Grab.app/TimerDone.snd` afterwards added 90,112 samples,
74,196 nonzero, peak 3095, the same as without the filter. Then `echo responsive`
printed in Terminal and the run ended at 2732 million instructions with
`failure=none`. The three sound files' SHA-256 were unchanged afterwards.

`Scripts/repair-darkforest-sound.py SOURCE DESTINATION`, the other way, writes a new
copy of a stopped guest disk in which each frame of those three resources has its
length byte filled in with the frame's size. It changes 905 bytes, all of them zero
before, and nothing else on the disk. It refuses any resource whose SHA-256 is not the
one that was examined, refuses to overwrite a file and never writes to the source.
`Scripts/test-darkforest-repair.py` covers it with synthetic data. A disk made by it
(`/tmp/macxt-df-v2/run.log`) gave the same output as the filter.

Known limits:

- Nobody has listened to the output or compared it with a reference decoder. The
  figures above show plausible, unclipped audio, not correct audio.
- The last frame of Done and of Forest is shorter in the file than its presence bits
  call for (66 bytes where 82 and 80 are needed). The filter and the repair both give
  it a count. Left at zero, both sounds ended in a burst that reached full scale (about
  110 samples in Done); with it set the burst is gone. In the DMA stream that was
  traced, the bytes after Done's data were zeros, so the decoder reads zeros for the
  missing mantissas.
- `sndplay` output arrives in the test harness in whole 4096-frame buffers, so the
  very end of a sound played that way was not always captured.
- The CPU decoder in libsys (used by `sndconvert`) is not affected by the filter, and
  was not tried on a repaired file.
- Only mono format-19 streams are handled; stereo or format 20 ATC sounds with zero
  counts, if there are any, still play silence.
- Why the resources carry zero counts is not known.

`dspATCFrameHeaderThrough16BitHostTransfer` checks six header words through the host
port with TXH cleared and the decoder's CMP/JLE sequence.


Not done: the SSI and the SCI have their registers and nothing behind them, so nothing
is recorded through the SSI.

## Reference and attribution

The DSP56003 package was written from Motorola's manuals (its README's "Hardware
references"):

- DSP56003/005 User's Manual (DSP56005UM) — memory and operating modes, the host
  interface, and Appendix A, the data ROM listings;
- DSP56000 Family Manual (DSP56000UM) — the programming model and Appendix A, the
  instruction definitions;
- DSP56001/D, Appendix C — the companding ROM of the compatibility mode.

The board's side (`DSPBoard.swift`, the `NeXTDSP` module of MacXTBoard) was written for
MacXT from the sources its header names; the particulars no documentation specifies
(above) were learned from what NeXTSTEP writes and then relies on, each pinned by a test
and set down in `Packages/MacXTBoard/NeXTDSP/CLEANROOM_SPEC.md`. See [NOTICE](../NOTICE).

The ATC Sound Fix (`ATCFrameCounts.swift`) is by Todd Bruss, written from NeXT's
decoder source (SoundKit `atd_dsp`, in Apple's Darwin 0.1 release) and from the sound
data as MacXT's DMA carries it to the DSP.

This is a functional model, not a claim of cycle-accurate hardware. No ROM images or
guest binaries are included.

## Verification commands

- `swift build -c release`
- `swift test --package-path ../DSP56003`
- `swift test -c release --filter guestUsesTheDSP`, with `MACXT_DSP_HD` (a NeXTSTEP 3.3 disk
  with the Developer tools; it is copied) and `MACXT_DSP_ROM`, `MACXT_DSP_TURBO_ROM` or both:
  NeXTSTEP builds and runs an array program (`Guest/DSPArrays`), `sndcompress` and the Music
  Kit's `playscore`, and the results are checked. Skipped without them.
- `swift test --package-path Packages/MacXTBoard --filter NeXTDSPTests`
- `swift test --filter DSPHostPortTests`
- `python3 Scripts/test-darkforest-repair.py`
