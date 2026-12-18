# 68040 block compiler (JIT): status

A plan to run straight-line 68040 code as AArch64 code, after BeigeBox's PowerPC compiler
(`../BeigeBox/Sources/BeigeBoxCore/PowerPC750+JIT.swift`). Nothing is compiled yet; this
page records the groundwork and what it was measured on.

## Where the time goes (before any compiling)

Release build, `--windowless`, NeXTSTEP 3.3 from `boot/nextstep33-hd.img` (a clone), the
Rev 2.5 v66 ROM, `--clock 1800000000 --instructions 600000000`: 11.6–12.4 s, about 50
million guest instructions a second. `sample` over 8 s of that run: of 4,259 samples in
`NeXTMachine.run`, 4,160 were in `MC68040.run`, and about 400 of those were device time
brought forward by a device access (`bringDeviceTimeForward` from `readByte`). The rest of
the CPU's share is fetch, decode and execute: `executeFast`, the `run` loop, `fastOperand`,
`executeInstruction` and the integer instructions, `NeXTBus.readWord`. Interpreting the 68040
is about three quarters of the emulation thread's time, so it is what a compiler can speed up.

## Groundwork done

- **Main memory change tracking** (`NeXTBus.ramPages`, `NeXTBus.ramEpoch`, `RAMPages.swift`).
  Every CPU store into RAM advances its 4 KB page's counter. Every other change advances
  the RAM epoch: DMA (counted by `DMAController.memoryStores` at each of its six writes into
  memory and noticed after device time moves) and anything that changes `NeXTBus.ram`
  (its `_modify` accessor; the CPU's own paths use `ramBytes`). A compiled block whose page
  counter and epoch are unchanged need not have its words compared with memory again.
  Same picture and end state as before on the run above, and no measurable cost
  (51.5 and 51.8 million a second against 51.1 and 48.5). `Tests/MacXTTests/RAMPagesTests.swift`.
- **In M68K**: `MC68040RegisterBlock` (D0–D7, A0–A7, PC, SR and helper addresses at a fixed
  address, loaded from and stored back to an `MC68040`), `ARM64Assembler` (ported from
  BeigeBox) and `CodeArena` (one MAP_JIT region, W^X switched per thread, instruction cache
  invalidated). `Tests/M68KTests/CompiledCodeTests.swift` runs assembled code on the block.
- **First compiled instructions** (M68K `MC68040BlockCompiler`): runs of one-word instructions
  on registers only (MOVEQ; MOVE/MOVEA between registers; ADDQ/SUBQ; ADD, SUB, CMP, AND, OR,
  EOR, ADDA, SUBA, CMPA on registers; CLR, NEG, NOT, TST, SWAP, EXT, EXTB, EXG), 5,888
  opcodes, become AArch64 code with exact condition codes (bytes and words are worked at the
  top of a host register so the host's flags are the 68K's). Each of them alone, and 4,000
  random runs of up to 64, give the interpreter's registers, PC and SR exactly
  (`Tests/M68KTests/MC68040BlockCompilerTests.swift`).
- **Blocks in the run loop** (M68K `MC68040BlockCache`, `MC68040.run(…, blocks:)`; MacXT
  `--windowless --jit`). A run of two or more compiled instructions at the PC is compiled
  once, its words read again and compared before each use, and run on the register block.
  On the benchmark above: the same registers, PC and picture as without it; 131,126 blocks
  compiled, 28.8 million runs, 84.4 million instructions (14.1%). No faster yet (11.9 s
  against 11.8 s): the blocks are short (2.9 instructions on average), and each run copies
  the registers in and out and fetches its words again. `Tests/M68KTests/MC68040BlockRunTests.swift`.

## Next

1. A block cache in M68K keyed by host address and guest PC, checked with the page counter
   and epoch, whose blocks at first only call the interpreter for each instruction; the
   batch loop in `MC68040.run` tries a block before interpreting. Compare boots with and
   without it, picture for picture.
2. Memory operands ((An), (An)+, -(An), d16(An)) through load/store helpers, and Bcc/DBcc
   ending or looping a block, so blocks cover the loops that matter.
3. Condition codes kept in the host's flags within a block (the host's carry after a
   subtract is the inverse of the 68K's; X is kept apart).
4. `com.apple.security.cs.allow-jit` in `Bundle/Entitlements.plist` once the app runs
   compiled code (not before: nothing in the app maps executable memory yet).
