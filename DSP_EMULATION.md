# DSP emulation

## Status

MacXT emulates the Motorola DSP56001 of the NeXT boards.

- **The processor** is `Sources/MacXT/DSP56001.swift`: the instruction interpreter (data
  ALU, parallel moves, the address generation unit's modes, loops, the stack and the
  interrupt pipeline), the internal X, Y and P memories, the external memory when the
  board enables it (32768 words on the 68040 boards, which is Previous's memory
  expansion setting for them, 8192 on the 68030 board), the peripheral registers and the
  host interface with its DMA modes. In mode 1 the 512 words that the host sends are
  loaded directly, which is the bootstrap ROM's work, and the program then starts at P:0.
- **The board's side** is in `Sources/MacXT/BoardRegisters.swift` and `DMA.swift`: the
  host port's eight byte registers at `$02008000`; reset, start, mode and the memory
  switch through SCR2; the host request and TXD interrupts to the CPU at level 3 or 4;
  and the DSP DMA channel, which moves the host port's bytes to and from main memory
  and raises IRQB at the end of a block when SCR2 asks for it. The DSP runs 25 clocks
  for each microsecond of device time while it is out of reset.
- **Tests:** `Tests/MacXTTests/DSP56001Tests.swift` (the host loader and an echo, the
  host request, a multiply-accumulate loop, a host command, ASR's sign, address
  wrapping and the memory images) and `Tests/MacXTTests/DSPHostPortTests.swift` (reset
  values, the 68040 mirror, a program run through the bus, DMA to memory, the SCR2 bits).

Checked against Previous's C core (compiled outside the project, not part of it): the
latest release-suite run passed 300 randomized differential cases (400 instructions
each, including host traffic). Earlier investigation recorded separate 3000-program
and 1500-host-traffic runs, plus approximately 830,000 DarkForest DSP instructions
compared in lockstep for registers, program counter and host reads. That guest trace
was not a comparison of every memory location.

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

`DSP56001.swift` is a port to Swift of the DSP emulation in Previous, and the board's
side follows the same source.

The ATC Sound Fix (`ATCFrameCounts.swift`) is not from that source. It is by Todd Bruss,
has no code of Previous in it, and was written from NeXT's decoder source (SoundKit
`atd_dsp`, in Apple's Darwin 0.1 release) and from the sound data as MacXT's DMA carries
it to the DSP.

Reference repository: `https://github.com/itomato/Previous`
Pinned revision: `3c34677e95daecf4d7bfbbfc016d0e19717988ea`
Paths are under `src/` in that revision.

- `dsp/dsp_cpu.c`: the instruction interpreter, memories, registers and interrupts.
- `dsp/dsp_core.c`: reset, the host interface, its buffered transfers and the fast
  mode-1 loader.
- `dsp/dsp.c`: the choice of start mode, the scheduling of the DSP, and the order of
  the bytes in packed and unpacked DMA.

Those files are "DSP M56001 emulation, (C) 2003-2008 ARAnyM developer team" (`dsp.c`:
2001-2008, with "Adaption to Hatari (C) 2008 by Thomas Huth"), under the GNU General
Public License, version 2 or any later version. The port keeps that attribution in the
file's header and is distributed under the same terms; see [NOTICE](NOTICE).

This is a functional port, not a claim of cycle-accurate hardware. No ROM images or
guest binaries are included.

## Verification commands

- `swift build -c release`
- `swift test --filter DSP56001Tests`
- `swift test --filter DSPHostPortTests`
- `python3 Scripts/test-darkforest-repair.py`
