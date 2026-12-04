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

Checked against Previous's C core (compiled outside the project, not part of it): 3000
random programs of 400 instructions each, with host port reads and writes between
them, matched it after every instruction (registers, internal memories, host port), and
the 830,000 instructions DarkForest makes it run matched it in lockstep (registers,
program counter, every host port read).

DarkForest (NeXTSTEP 3.3, NeXTstation Turbo Color): the app no longer stops at
"Sizing"; it finishes and the machine keeps running. Its sounds are ATC-compressed and
still play as silence: the DSP decoder ends at the first frame, whose first word is
`$0007` and which the decoder requires to be above `$FF`. The kernel clears TXH before
its 16-bit DMA, so the word reaches the DSP as `$000007`. With a nonzero byte forced
into TXH (an experiment, not in the code) the decoder produced the sound (peak 4586 of
32767). Where real hardware gets that byte is not known.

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
