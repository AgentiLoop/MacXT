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

With the unmodified disk the emulator stays up but plays silence: a headless run on a
copied NeXTSTEP 3.3 disk (NeXTstation Turbo Color) reached 1366 million CPU
instructions with `failure=none` and 17,780 output samples, all zero. The installed
ATC core reads a word at P:$013C, compares it against $FF at P:$0140 and leaves normal
decoding at P:$0141 when it is <= $FF; a frame that starts `00 07` is such a word.

`Scripts/repair-darkforest-sound.py SOURCE DESTINATION` writes a new copy of a stopped
guest disk in which each frame of those three resources has its length byte filled in.
The length comes from the frame itself: 54 bytes of header, exponents and presence
bits plus one 4-bit mantissa for each presence bit, rounded up to a 16-bit word; a
frame with exponent 16 is 2 bytes. It changes 905 bytes, all of them zero before, and
nothing else on the disk. It refuses any resource whose SHA-256 is not the one that
was examined, refuses to overwrite a file and never writes to the source.
`Scripts/test-darkforest-repair.py` covers it with synthetic data.

Result on a disk made by the tool (`/tmp/macxt-df-v2/run.log`): launching DarkForest
gave 34,164 samples, 33,032 nonzero, peak 4586; `sndplay` of Forest and RipButton
then brought the total to 968,052 samples with peak 9010; no sample reached 32000;
after it `echo responsive` printed in Terminal and the run ended at 2490 million
instructions with `failure=none`. The DSP emulation is unchanged: no forced TXH byte
and no replacement sound.

Known limits:

- Nobody has listened to the output or compared it with a reference decoder. The
  figures above show plausible, unclipped audio, not correct audio.
- The last frame of Done and of Forest is shorter in the file than its presence bits
  call for (66 bytes where 82 and 80 are needed). The tool still writes the full
  length. With that byte left at zero both sounds ended in a burst that reached full
  scale (about 110 samples in Done); with it set the burst is gone. The missing
  mantissas are not in the file. Three copies of Done found in the guest's memory
  were each followed by zero bytes, but what the decoder receives was not traced.
- `sndplay` output arrives in the test harness in whole 4096-frame buffers, so the
  very end of a sound played that way was not always captured.
- The CPU decoder in libsys (used by `sndconvert`) was not tried on a repaired file.
- Why the resources carry zero length bytes is not known.

Control, unchanged resources: `sndplay /NextApps/Grab.app/TimerDone.snd`, whose first
frame begins $6E06, produced 90,112 samples, 74,196 nonzero, peak 3095
(`/tmp/macxt-df-terminal/valid.log`). `dspATCFrameHeaderThrough16BitHostTransfer`
checks six header words through the host port with TXH cleared and the decoder's
CMP/JLE sequence.


Not done: the SSI and the SCI have their registers and nothing behind them, so nothing
is recorded through the SSI.

## Reference and attribution

`DSP56001.swift` is a port to Swift of the DSP emulation in Previous, and the board's
side follows the same source.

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
