# Coprocessor overhaul: DSP56001 and i860

Status: DSP built, i860 not started; see "Where it stands" below. Both packages cite the Motorola and Intel manuals for what they do, and so does everything proposed here; where the code came from is in PROVENANCE.md.

## The idea in one line

**Compile against the event horizon.** Both coprocessors only ever see the outside world
through a handful of doors (the DSP's host port, SSI and DMA; the i860's NeXTBus mailbox,
INT pin and video blanks). The emulator always knows the earliest cycle at which any of
those doors can change. So instead of checking for interrupts after every instruction, each
core is given a *horizon* ("nothing outside you changes before cycle N") and runs compiled
code at full host speed up to it. Exact timing is kept, because no event can arrive inside
the window, and per-instruction bookkeeping disappears.

On top of that sit two chip-specific tricks that a general JIT would not use.

## DSP56001: "the whole program is the block"

What the code shows today: `DSP56K.executeInstruction()` (DSP/Sources/DSP/DSP.swift:394)
fetches, decodes and executes one word at a time. Every instruction also shifts the delayed
register write (`delayedRegister`/`nextDelayedRegister`), runs the DO-loop end test
(`loopFetch`), checks REP and trace, and adds up `instructionCycles`. `DSPBoard` drives it
with `dsp.tick(clocks:)` once per microsecond (NeXTDSP/DSPBoard.swift:109).

What NeXT DSP programs look like (from the manuals' model of the chip, not measured): small
programs in 512 words of internal P memory (plus optional external RAM), uploaded once by
the host and then run for a long time, almost all of it in DO/REP loops of MAC + parallel
moves.

The design:

1. **Program epochs, not blocks.** Writes to P memory bump an epoch counter. While the
   epoch holds, the whole of P memory is translated once into one native function per
   entry point. A DO loop becomes a real ARM64 loop with LC in a host register; the system
   stack push and pop of DO are not performed inside the loop and are written out only on
   exit (or when the horizon is reached mid-loop). REP becomes a counted loop around one
   instruction.
2. **The accumulator is a host register.** A and B (56 bits) live sign-extended in two
   64-bit ARM64 registers. The fractional MAC (24 x 24 signed, shifted left one, added to
   56 bits) fits in 64 bits, so `MAC X0,Y0,A` is one `SMADDL` (signed 32 x 32 + 64) with an
   operand pre-shifted at load. X0/X1/Y0/Y1 and R0–R7/N0–N7/M0–M7 are pinned too.
3. **Lazy condition codes.** The CCR (L E U N Z V C) is costly and almost never read in an
   inner loop. The compiler keeps "last ALU result + kind" and builds the CCR only where it
   is read (Tcc, Jcc, Bcc conditions, MOVE from SR, block exit). Limiting (L) and the
   scaling-mode rounding are applied only on moves out of A/B, as the manual defines them.
4. **Parallel moves are a bundle.** Each instruction's ALU op and its one or two moves all
   read the old register values. The compiler treats the word as one SSA bundle, so no
   temporary copies are needed.
5. **Static cycle counts.** `instructionCycles` is known when an instruction is decoded,
   except for external wait states, which come from fixed bus configuration (BCR). Each
   compiled region carries its cycle cost, so time stays exact with one add per region, and
   a region that would cross the horizon is run instruction by instruction to the edge.
6. **Modulo and bit-reverse addressing** (M registers) are specialised per program epoch:
   linear (M=$FFFF) becomes a plain add, modulo becomes a compare-and-subtract, and
   reverse-carry becomes `RBIT`-based. The interpreter today works out the mode on every
   access (`stepped(pointer:modifier:current:by:)`, Addressing.swift:43).

## i860: "erase the pipelines"

What the code shows today: `Stepper.run` (I860/Sources/Execution.swift:29) already has a
cached-line fast path (`quietLane`) and runs about 174 million instructions a second on an
M4 (I860/README.md:134-136), against a 33 MHz real chip. The cost is in the general path:
dual-instruction mode latches, KNF, the delay slot, and the FP pipelines, which are
modelled as stages that shift every cycle (FloatingPointPipelines.swift).

The i860 exposes its pipelines to software: a `pfadd` issued now delivers the result of the
`pfadd` issued three adder stages ago. That is awkward for an interpreter and very good for
a compiler, because the contents of each stage are known when the code is translated.

1. **Pipeline erasure.** Within a compiled trace, each pipeline stage is a *name*, not
   storage: the result that pops out at instruction i+3 is just the SSA value computed at
   instruction i. The shifting disappears. Real pipeline state (adder 3, multiplier 3 or 2,
   load 3, graphics 1) is written to the `I860` structure only at trace exits, traps and the
   horizon, exactly as the interpreter would hold it, so the interpreter can always resume.
2. **The whole FP file lives in NEON.** f0–f31 (32 x 32 bits, used as 16 doubles) fit in
   eight 128-bit V registers, pinned for the whole trace. Dual-operation pfam/pfsm rows
   (Table 6-2, already data in DualOperations.swift) become fused NEON sequences.
3. **The graphics unit is SIMD.** `faddp`/`faddz` field-wise adds with MERGE, `fzchk` and
   the pixel operations at PS 8/16/32 map to NEON lane-wise adds, `UMIN`/compares and
   mask/shift merges, one or two host instructions each.
4. **Dual-instruction mode as a compile-time property.** Whether a pair is dual-issued
   depends only on D bits in the instruction stream and the entry mode, so traces are keyed
   by (address, dual state, KNF). The core half and FP half are then just two instructions
   in one bundle; the latch work in `finishCycle` vanishes from compiled code.
5. **Loop lifting for the rendering kernels.** NeXTdimension's work is blits, fills and
   PostScript rasterising into its frame buffer. A trace that is a recognisable copy or
   fill loop over RAM (checked by the shape of its compiled IR, not by a guessed signature)
   is replaced by `memmove`/`memset`-style host code for the iteration count, with the
   registers and pipeline state written as if every iteration had run.
6. **Run it on its own core (optional, phase 3).** The board talks to the 68040 only
   through the NeXTBus slot. With a horizon given by the next host access to the slot, the
   i860 could run on a second host thread between sync points instead of the current
   catch-up every 32 host instructions (`DimensionPace.interval`, DimensionSlot.swift:68).
   A deterministic mode (today's lockstep) stays the default for tests.

## Shared pieces

- **One back end.** M68K already has `ARM64Assembler` and `CodeArena` (MAP_JIT, W^X per
  thread) from the 68040 JIT work (JIT.md). Both coprocessors would use them through a
  small shared package so the DSP and I860 packages do not depend on M68K.
- **Tier 0 without JIT.** Where MAP_JIT is unavailable (no `allow-jit` entitlement), each
  core falls back to a pre-decoded threaded interpreter: words decoded once per epoch into
  a table of (handler, operands), still running against the horizon. This alone should
  remove the decode `switch` and most per-instruction checks.
- **Proof by difference.** Every compiled region is checked against the existing
  interpreter on random programs and on the existing fuzzers (I860 already has a noise fuzz,
  I860/README.md), and the four headless boots (NeXTSTEP 3.3 and OPENSTEP 4.2, MegaPixel
  and NeXTdimension) must end with the same screen text.

## Order of work

1. Profile a NeXTSTEP 3.3 boot on the NeXTdimension and a Music Kit / sound playback run,
   and add a DSP benchmark like `I860_BENCH`. If neither core shows up, stop here.
2. Horizon API in both cores (`run(until cycle:)`) driven by DSPBoard and Dimension.
3. Tier 0 pre-decoded interpreters behind a flag; differential tests.
4. DSP tier 1 (program epochs, SMADDL MAC, lazy CCR, native DO/REP).
5. i860 tier 1 (pipeline erasure, NEON FP file, graphics SIMD), then loop lifting.
6. Optional: i860 on its own thread.

## Step 1 result (2026-12-18, Apple M4, release builds)

* **Core benchmarks.** `DSP_BENCHMARK=1 swift test -c release --filter dspThroughputBenchmark`
  (DSP): 352 million clocks a second, against the 50 or 66 MHz MacXT ran the DSP at (25 since 24 December 2026)
  (DSPBoard.swift:35-45), so about 5 to 7 times real time. `I860_BENCH=1 swift test -c
  release --filter benchmark` (I860): 192.9 million instructions a second, against the
  board's then-configured 33 MHz, about 6 times real time.
* **NeXTSTEP 3.3 boot with the NeXTdimension.** `MacXT --windowless --rom
  roms/68040/Rev_2.5_v66.BIN --hd <copy of boot/nextstep33-hd.img> --no-cd-drive --clock
  1800000000 --dimension roms/NeXTDimension/dimension_eeprom.bin --instructions 600000000`:
  48 guest seconds in 12.21 host seconds (49.2 million 68040 instructions a second). A
  25-second `sample` of it: 3,409 samples in `NeXTMachine.run`, of which 270 (7.9%) are
  under `Dimension.advance` (the i860). No sample is in the DSP: it does no work in this
  boot. The rest is the 68040 interpreter and the bus (`executeFast`, `fastOperand`,
  `NeXTBus.readWord`, ...).
* **Conclusion.** By the rule in step 1, stop here for now. A perfect i860 compiler could
  save at most 7.9% of this boot (12.2 s to about 11.2 s), and a DSP compiler nothing. The
  68040 JIT (JIT.md) is where the time is. Not measured yet: a run where the DSP works
  (sound playback, Music Kit; the windowless mode has no sound) and i860-heavy drawing
  after the boot (Workspace and PostScript on the board's screen); either could change
  this.

## Progress

- **DSP Score** (DSP 6341a95): decoder and Score share `Cue`; the Score plays runs of
  parallel-move words in one loop; `ScoreTests` compares both ways on random programs.
- **DSP decoded notes** (DSP 3bc2829): the Score keeps one decoded note per P address,
  re-decoded when the word in memory changes (no write hooks). X:Y: dual moves are taken
  apart once into `MoveUnit.DualMove`, which the interpreter uses too, so there is one
  decoder. `scoreDecodesAgainWhenProgramMemoryChanges` covers self-modifying programs.
- **DSP decoded memory moves** (DSP 43df512, d999111): X: / Y: and class I moves are also
  taken apart once (`MoveUnit.SingleMove`, `ClassOneMove`), shared with the interpreter.
  `MoveFieldTests` pins their space and input-register fields, which no earlier test did.
- **DSP lazy condition codes** (DSP 3d3ec9d): data ALU operations note what they owe SR
  (`PendingFlags`: last result, V, C, L latch; consecutive notes merge exactly) instead of
  computing E U N Z V C L each time. SR settles only when its condition codes are read
  (conditions, carry users, NORM, MOVEC/stacked SR) or SR is written (`status`); the mode
  bits (loop flag, trace, scaling, mask) are read unsettled (`srModes`). All raw SR access
  is confined to those accessors, and `registerBank` seen from outside is always settled.
  `LazyFlagsTests` pins MOVEC from SR right after an operation.
- **DSP loop phrases** (DSP, Score.swift "Phrases"): a DO loop whose body is in on-chip P
  memory and made only of single-word parallel moves is checked against memory once when
  the loop reaches its first word, then played iteration after iteration from its notes,
  the loop-end test only on the last word. Sound because such a body cannot touch SR, LA,
  LC, the stack or on-chip P memory. The phrase is the unit the compiler will turn into one
  native loop. The random tests had been generating REP where they meant DO (0x0600A0 is
  REP #, DO # is 0x060080); they now generate both, and `scorePlaysLoopPhrasesExactlyAsTheInterpreter` covers phrases.
- **DSP phrase compiler** (DSP, PhraseCompiler.swift): phrases whose words are X:Y: loads
  into X0/X1/Y0/Y1 through (Rn), (Rn)+, (Rn)- or (Rn)+Nn, with MPY/MAC (no rounding) or no
  operation, become one native AArch64 loop. X0-Y1 sit in host registers as 24 bits at the
  top of 32, A and B as 56 bits at the top of 64, so MAC is SMULL plus ADDS/SUBS (ASR #7)
  and the host V flag is the DSP's 56-bit overflow; the loop hands back last V and any V,
  all that `PendingFlags` needs. Native code runs whole iterations only, never the last,
  and only when no interrupt can be requested, no address register write is pending, every
  pointer is linear and every address of the run is on-chip (checked in Swift per entry);
  the Swift phrase player finishes from the same state. One-word loops whose pointers do
  not move are left alone (they may be waits the interpreter parks on). The arena is shared
  by all processors, locked, 64 MB, never reused while the process lives. Tests compare
  native, Swift player and interpreter on random compiled-subset loops, sweep MAC overflow
  across the native/Swift boundary, and check waiting loops stay interpreted. Found on the
  way: concurrent tests installing code at once overwrote each other's (hence the lock).
- **DSP ring buffers in compiled loops** (DSP): modulo pointers (Mn = 1...$7FFF) stepping
  by (Rn)+ or (Rn)- wrap in native code with an add, a compare and a conditional select
  against ring bounds passed in per entry. Code is keyed by loop body and the set of ring
  pointers, so linear pointers pay nothing. Entry requires each ring pointer to start
  inside its ring and the ring to be on-chip; reverse-carry and (Rn)+Nn on a ring stay
  interpreted. `compiledLoopsWalkRingBuffersAsTheInterpreter` runs a FIR shape over rings
  of sizes 2, 5, 12, 16 and 100.
- **DSP compiled stores, A/B moves, rounding** (DSP c9c9619): compiled loops now take X:Y:
  stores, A or B as the move register (stores through the limiter, which latches L; loads
  sign-extended with A0 cleared) and MPYR/MACR (convergent rounding at bit 23, the
  rounding add's V folded into V). Limiting and rounding depend on the scaling mode, so such
  bodies run natively only with scaling off. A body whose last multiply's accumulator is
  loaded at or after that multiply is refused (its flags would be lost). Found and fixed:
  native stores wrote through a read-only pointer into X/Y RAM still shared with copies of
  the processor (copy-on-write), changing the copies; `compiledStoresLeaveCopiesAlone`
  pins it. `compiledEdgesMatchTheInterpreter` covers rounding ties, rounding overflow and
  the refused shape, which random data rarely reaches.
- **DSP compiled REP** (DSP f9cd849): `REP #n` of one compiled-subset word runs every pass
  but the last natively (a repeated word is not interruptible and never a wait); the
  interpreter takes the last pass, which ends the sequence and restores LC. DO loops and REP
  share `runNative`. `compiledRepeatRunsExactlyAsTheInterpreter` covers counts up to 255 and
  65,536, rings and interrupts raised mid-sequence.
- **DSP adaptive horizon** (MacXT, BoardRegisters.swift "DSP time: an adaptive horizon"):
  with no DMA armed the DSP falls behind the board clock and catches up in one slice when
  anything can see it (host port, SCR2, reset, a channel armed, the horizon running out).
  The horizon doubles from 1 to 64 microseconds while the DSP's CPU interrupt lines stay
  put and drops to 1 when they move. A catch-up runs the owed microseconds exactly as
  single ones (`DSPBoard.catchUp`, checked by `catchingUpMatchesSingleMicroseconds`), so
  only the CPU's view of the interrupt lines can be late, by at most the horizon. A DSP
  working alone no longer holds the 68040 to one-microsecond batches.
- **DSP compiled loops in the machine** (MacXT, DSPCompiledLoopTests.swift): the first test in
  which the phrase compiler runs inside the emulated machine rather than on a bare processor.
  Through the bus, the host bootstraps a program over the host port, sends 32 X and 32 Y words
  by programmed I/O, and the DSP runs a nested `DO #10 { DO #4095 { MAC } }` and
  `DO #200 { REP #255 MAC }` with X:Y: loads over two 32-word rings, then sends A1, A0, B1, B0
  back. Nothing looks at the DSP while it computes (about 3.7 ms of guest time), so the horizon
  climbs to 64 microseconds. Checked: the four words are the sums worked out in Swift; native
  code ran 88,068 words; with the phrase compiler off and with the Score off (interpreter alone)
  the words, the register bank and the microsecond at which the CPU sees the host interrupt are
  the same; a host polling the ISR every step sees the reply first, and the interrupt line shows
  it at most a horizon later (6 microseconds in this run). Test hooks only:
  `DSPBoard.setFastPaths(score:phraseCompiler:)`, and `NeXTBus.dspBoard`, `dspHorizon`,
  `setDSPFastPaths`.
- **allow-jit** (2026-12-18): `Bundle/Entitlements.plist` already carries
  `com.apple.security.cs.allow-jit` (true), and `Bundle/make-app.sh` signs the app with it
  when it signs with a Developer ID and the hardened runtime. An ad-hoc signed build gets no
  entitlements and no hardened runtime, where MAP_JIT needs none. The DSP's code arena is a
  MAP_JIT region like the 68040 JIT's (PhraseCompiler.swift), so the shipped app covers both;
  signing was not changed.
- **i860 host-side horizon: studied, not built** (2026-12-18). Today `DimensionPace`
  (DimensionSlot.swift) catches the board up to the host's instruction count at most every 32
  host instructions when stepping and between batches capped at 512 (more while the i860
  idles, up to its next retrace), and `NeXTMachine.catchUpBoard` then copies the board's
  interrupt request to the slot line. A horizon that let the board fall further behind (or run
  ahead) is not provably the same run, for three reasons found in the code. (1)
  `Dimension.advance(nanoseconds:)` is not split-invariant: each `run(instructions:)` call
  counts a quiet run, after enough of them executes up to 64 extra `cycle()`s outside the budget
  to look for a sleep loop, and on waking from sleep keeps at most 2,700 instructions of the
  budget (DimensionExecution.swift `run`), so one catch-up of 2n nanoseconds and two of n leave
  different boards. (2) The board's interrupt to the CPU (`ndIRQ`) is known only after the i860
  has run; merging catch-ups would show it later, which changes the 68040's run. (3) Host
  accesses to the board's memory and registers go straight to `dimension.board` without a
  catch-up (NeXTBus `hostByte`, `readWord`, `longRead`, writes), so they see the board as of
  the last catch-up; moving catch-ups moves what they see. Only the idle cap, which exists
  already, is safe by construction. Making (1) hold would be a change inside the board's
  scheduler with its own proof, and (3) would need the slot accesses to bring the board
  forward to the exact instruction, as `enterDeviceSpace` does for the board's own devices:
  both change today's timing, so neither is an equivalence.

## Where it stands (2026-12-18)

DSP: built. Adaptive horizon (MacXT), shared decoder and decoded notes, lazy condition codes,
DO-loop phrases, and the AArch64 compiler for DO and REP over the signal-processing core
(X:Y: loads and stores with X0-Y1/A/B, MPY/MAC/MPYR/MACR, linear and ring pointers). Still
interpreted: reverse-carry addressing, (Rn)+Nn on a ring, the other parallel-move formats
inside compiled loops, rounding or limiting with scaling on, and anything off-chip.

DSP in the machine: `dspCompiledLoopsRunInTheMachineAsTheInterpreter` runs DO and REP MAC loops
through the bus and checks the native code, the Swift player and the interpreter agree, words,
registers and interrupt timing, with the 64-microsecond horizon reached.
Checked with the DSP and I860 sources as they stood on 2026-12-18: the full MacXT suite (410
tests) passes, and headless NeXTSTEP 3.3 boots (Rev 2.5 v66 ROM, `--clock 1800000000`) reach the
Workspace, 1,125 million instructions in 11.0 host seconds without the board and 600 million in
14.0 with the NeXTdimension (both screens at the Workspace).

i860: not started. Read for it: the run loop (Execution.swift) already has a quiet lane over
pre-classified cached lines, the pipelines are small value types (FloatingPointPipelines.swift)
and the graphics unit is already lane-wise SWAR (GraphicsInstructions.swift `laneSum`), so the
cheap parts of the plan are done in another form. What is left is the native trace compiler
(pipeline erasure, FP file in NEON, graphics in NEON, loop lifting) and the second thread.
Each needs IEEE rounding modes, fsr result status and precise traps in native code, which is
a project of its own. A host-side horizon was studied and not built: it cannot be proved to give
the same run (Progress, "i860 host-side horizon").

## Open questions

- How much host time either core takes during a real boot: 7.9% (i860) and 0% (DSP) in
  the NeXTSTEP 3.3 boot above; other workloads unmeasured.
- Whether NeXT's DSP programs ever modify P memory inside a hot loop (would make epochs
  churn): unknown; the epoch counter will show it.
- How i860 traps raised inside a compiled trace restore the exact `fir` and pipeline
  stages: the plan is to write state out at every instruction that can fault, but the cost
  of that is not measured.
