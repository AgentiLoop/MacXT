# DSP emulation: host-interface foundation

## Status

`Sources/MacXT/DSPHostInterface.swift` implements the DSP56001 host port in Swift.
It is deliberately **not connected to BoardRegisters yet**. There is no DSP
instruction interpreter in this addition, no DMA memory transfer, no SSI, and no
new audio output. DarkForest's compressed-sound hang is **not fixed** by this work.
Guest sound preferences and disk images are not changed.

Implemented:

- ICR/CVR/ISR/IVR masks, reset values, and eight-byte register aliases.
- Separate transmit/receive latches and two-stage buffering in both directions.
- Low-byte transfer/acknowledgement, TRDY/TXDE/RXDF, and HREQ calculation.
- DSP-side HCR/HSR flags and host receive/transmit/command interrupt requests.
- Host-command acknowledgement and vector selection (command number times two).
- ICR INIT flushing and DMA word-width/direction decoding (not a DMA engine).
- Accelerated mode-1 host bootstrap: 512 24-bit P-memory words or early HF0
  completion. Completion is a state transition, not instruction execution.
- Reset retains loaded P RAM; separate value copies do not share mutable state.

`Tests/MacXTTests/DSPHostInterfaceTests.swift` covers these behaviors with eight
Swift Testing functions, including four parameterized DMA-mode cases.

## Reference and attribution

Reference repository: `https://github.com/itomato/Previous`
Pinned revision: `3c34677e95daecf4d7bfbbfc016d0e19717988ea`
Paths below are under `previous-code/src/` in that revision; line numbers refer
to the raw files, not a browser's normalized rendering.

- `dsp/dsp_core.c:661–714`: reset, host status, DMA reset.
- `dsp/dsp_core.c:1037–1278`: TRDY/HREQ, buffered transfers, host register access,
  INIT, and accelerated bootstrap completion.
- `dsp/dsp_cpu.c:1207–1220`: command acknowledgement and interrupt vector.
- `dsp/dsp_cpu.c:1425–1447`: DSP HCR/HTX and interrupt masks.
- `dsp/dsp.c:139–169`: packed/unpacked DMA byte sequencing.
- `dsp/dsp.c:268–298`: bootstrap selection and DSP execution scheduling.

The port preserves the original DSP code's ARAnyM attribution and
GPL-2.0-or-later license notice. No ROM images or guest binaries are included.
This is a functional reference port, not a claim of cycle-accurate hardware.
INIT recomputes TRDY immediately from the emptied buffers; the reference's ICR
write path updates HREQ but does not explicitly recompute TRDY at that point.
Reset initializes all local data latches to zero for deterministic tests.

## Next integration steps

1. Implement the DSP56001 core (24-bit X/Y/P memory, registers, instruction
   decode, parallel moves, address-generation unit, arithmetic/condition codes,
   stack, loops, and interrupt dispatch). Bootstrap completion supplies P:0,
   R0=bootstrapCount, OMR=2. `acknowledgeCommand` must only run when accepted.
2. Connect SCR2 reset/start/memory controls and host-port mapping. Route HREQ to
   the board interrupt in PIO mode or to DMA requests in DMA mode.
3. Implement DSP DMA and IRQB block completion, including different Turbo and
   non-Turbo unpacked byte ordering. Decode-only DMA state is insufficient.
4. Schedule DSP execution with the CPU and add SSI where needed.
5. Boot a copied disk, launch DarkForest with sound enabled, verify nonzero audio
   samples and responsive guest applications. Only then claim a sound-path fix.

## Verification commands

- `swift build -c release`
- `swift test -c release --filter dspInterface`
- `swift test -c release --skip-build`
