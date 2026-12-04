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

### DarkForest investigation

A fresh headless run on a copied NeXTSTEP 3.3 disk (NeXTstation Turbo Color) reached
DarkForest's directory window and 1366 million CPU instructions with `failure=none`.
Its 17,780 collected output samples were all zero. This is not a sound fix.

The installed ATC core calls its input routine at P:$013C, compares the word against
$FF at P:$0140, and branches to end-of-stream padding at P:$0141 when it is <= $FF.
The sound resources themselves already contain those small words: at file offset
$30, Done and RipButton start with $0007 and Forest starts with $0010. Direct
extraction from the installation `user.iso` gives the same bytes; Done's file starts
at ISO offset $10A9C000. The bytes are not evidence of a DMA truncation bug.

Control: running `sndplay /NextApps/Grab.app/TimerDone.snd` in the same headless
configuration, without changing TXH, produced 90,112 samples, 74,196 nonzero, peak
3095. This is also method-2 ATC; its first frame begins $6E06, not $0007. A subsequent
`echo responsive` printed its output and the guest reached 1480 million instructions
with `failure=none`. Nonzero output proves this playback path works, not bit-exact
hardware fidelity or correct playback of DarkForest's resources.

`dspATCFrameHeaderThrough16BitHostTransfer` tests six boundary/resource-header values
through the host port with TXH explicitly cleared, then executes the decoder's
CMP/JLE sequence. All six cases pass. No forced high byte, replacement sound,
production emulation change or original disk modification is part of this investigation.
Why DarkForest ships zero frame-length bytes and how it should handle them remains
unresolved; the earlier forced-TXH experiment is not a justified hardware correction.

Local reproduction evidence (temporary files):
- `/tmp/macxt-df-current/run.log`: DarkForest launch, silence and CPU status.
- `/tmp/macxt-df-terminal/valid.log`: control playback and shell responsiveness.
- `/tmp/df-atc19-scan.log`: method-2 sound headers extracted from the installation ISO.
- `/tmp/df-header-test.log`: six host-transfer/header comparison cases.
- `/tmp/df-suite.log`: release suite, 270 tests passed.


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
