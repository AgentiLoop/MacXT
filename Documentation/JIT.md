# 68040 block compiler (JIT): status

A plan to run straight-line 68040 code as AArch64 code, after BeigeBox's PowerPC compiler
(`../BeigeBox/Sources/BeigeBoxCore/PowerPC750+JIT.swift`). This page records the groundwork,
the work since, and what each step was measured on.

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
- **MOVE/MOVEA with memory operands** ((An), (An)+, -(An), (d16,An), any size, either side).
  Loads and stores go through helpers into the run's own bus, translation included, with the
  bus told before each access which instruction of the run is making it. A faulting access
  ends the block before its instruction and is thrown from the run loop as the interpreter's
  would be (a store translation fault the 68040 holds back is left to the interpreter); a
  device access or a store into the block's own code ends the block after the instruction.
  Tested against the interpreter on 7,500 random programs (five seeds) over a bus with a
  bus-error window and a device window that logs every access with its instruction, the
  programs storing into themselves. Benchmark: same registers, PC and picture; 27.1% of
  instructions compiled (162.4 million in 53.5 million runs); 11.84 s with and without
  `--jit`. That took a 64K-slot table (16K recompiled 625,000 blocks) and helpers stored as
  non-optional closures (an optional one was read through a thunk allocated per access).
  The random test also found an interpreter bug, fixed on its own: BFxxx Dn{Dm:w} with a
  negative offset in Dm trapped the host.
- **Page versions instead of reading words again** (M68K `M68KBus.codeVersion`, NeXTBus:
  RAM epoch and page counter, ROM constant). A block whose physical page has the version it
  had when its words last matched memory runs without its words being fetched and compared.
  Benchmark: same picture and end state; 11.62–11.65 s with `--jit` against 11.78 s without,
  the first time compiled code is ahead. The random test now runs half its programs with
  versions and has no aliased memory (9,000 programs over six seeds match).
- **Bcc, BRA and DBcc** (byte and word displacements; not BSR or 32-bit ones). The 68K
  condition codes are put in the host's NZCV (C inverted) so each condition is one host
  branch; a branch taken leaves the block at its target, one not taken goes on in it, and
  BRA ends it. Blocks do not start on the copy-loop instructions the interpreter's block
  move runs in bulk (`MOVE.L (Ay)+,(Ax)+`, `MOVE.L Dy,(Ax)+`, DBF): starting there made
  every iteration a block run and cost 0.2 s. Every branch alone against the interpreter
  on random condition codes, and the random run test with branches inside its programs
  (6,000 more programs over four seeds), match. Benchmark: same picture and end state;
  35.5% compiled (212.8 million instructions in 68.9 million runs); 11.89–11.91 s, about
  what interpreting takes (11.78–11.96 s measured on this machine). Blocks still average
  3.1 instructions and every loop iteration is a block run of its own.
- **Loops inside a block.** A branch taken back to the block's own start goes round again
  in compiled code while the run has room for another whole pass (the block is called with
  the run's limit; w27 counts the passes' instructions, which the load/store helpers add to
  the instruction number they report). Device accesses and stores into the block's code
  still end it after the instruction. Benchmark: same picture and end state; 11.74–11.80 s
  against 11.85 s interpreted. Block runs fell only from 68.9 to 68.1 million: few hot loops
  in this boot close on their block's first instruction.
- **More operands, ALU, TST, CLR, immediates, NOP.** Counting, on the benchmark with
  `--jit`, which instructions still went to the interpreter put CLR.L to memory (23
  million), the NOP/RTS group (21 million), ANDI.L (14 million), MOVE.L from
  immediate/absolute/indexed sources (10 million) and OR/CMP/TST from memory at the top.
  Now compiled: any source of (An), (An)+, -(An), (d16,An), (xxx).W, (xxx).L, (d16,PC) and
  #data for MOVE/MOVEA, ADD/SUB/CMP/AND/OR `<ea>,Dn`, ADDA/SUBA/CMPA, TST; (xxx).W/(xxx).L
  destinations for MOVE; CLR of memory (no read, as on the 68040); ORI/ANDI/SUBI/ADDI/
  EORI/CMPI #data,Dn; NOP. 12,000 random programs over eight seeds, drawing from every
  compiled opcode with random extension words, match the interpreter. Benchmark: same
  picture and end state; 54.8% compiled (329 million instructions in 76.7 million runs);
  10.71–10.72 s against 11.82–11.93 s interpreted, about 10% faster.
  The random test had been able to pass a block a stale version: every trial makes a new
  bus whose page counters start again at 0, while the cache lives on. `codeVersion` now
  says a value must never come back for other contents while the same cache is in use
  (NeXTBus's never do: one cache per machine), and the test bus adds an epoch of its own.
- **Calls, returns, LEA and shifts.** BSR, JSR and JMP through (An), (d16,An), (xxx).W/.L
  and (d16,PC), RTS, LEA with those operands, and LSL/LSR/ASR #1-8 on a data register.
  Calls and returns end the block; RTS and JSR/JMP (An) leave it at a target worked out
  when it runs. A push whose store faults leaves A7 as it was. Every shift and LEA alone,
  a call/return test with the stack in RAM, on a device and in a bus-error window, and
  12,000 random programs over eight seeds (which now draw these too) match the
  interpreter. (LEA's pattern also matches EXTB.L, which is LEA's mode 0: caught by the
  opcode coverage test.) Benchmark: same picture and end state; 56.5% compiled (was
  54.8%); 10.76–10.78 s, no faster than before: these instructions mostly end blocks.
- **Fix: blocks kept the caller's registers only when they called a helper.** A block
  without memory access skipped saving x19-x28, yet LEA and JMP use w25 and an immediate
  operand w23: the Swift code around it could find those registers changed. Every block
  now saves them. Found when a first try at chaining (running the next block straight
  after one, registers left in the block) crashed on the benchmark; a trampoline test now
  checks x19-x28 across blocks of each kind. Chaining itself was dropped: 10.8 s against
  10.4 s without it, since many blocks end where no block starts and the fetch and lookup
  made for the next one were then made again by the run loop. A second test runs a block
  whose first store hits a write-protected page with the MMU on (the 68040 holds that
  store back), against the interpreter. Benchmark: same picture and end state;
  10.44-10.49 s against 11.71-11.77 s interpreted, about 11% faster.
- **In the app.** `--jit` works with a window too (`EmulatorSession`, from the command line
  only, not remembered), and `Bundle/Entitlements.plist` carries
  `com.apple.security.cs.allow-jit`, which the hardened runtime needs for the MAP_JIT
  region: the app built by `Bundle/make-app.sh` (Developer ID, runtime) compiled 342,715
  blocks on the benchmark with the same end state and picture as interpreting, and a copy
  signed without the entitlement printed "JIT: not available on this host; interpreting"
  and ran on interpreted. `make-app.sh`'s check against weakening entitlements is
  unchanged (allow-jit is not one of them: it does not allow memory both writable and
  executable at once).
- **32-bit branches, bit operations, LINK/UNLK, ASL, TST An.** From a new count of what
  the interpreter still ran under `--jit`: BSR.L (7.0 million), BTST #n,D0 (6.1 million),
  LINK and UNLK A6 (5.6 million each) and ASL.L #8 (4.6 million) were near the top. Now
  compiled: Bcc/BSR with 32-bit displacements; BTST/BCHG/BCLR/BSET on Dn with the bit
  number immediate or in a register; LINK.W and UNLK (A7 too); ASL #1-8 on Dn (V when the
  sign changed at some step); TST.W/.L An. Every register-only opcode alone (6,993 now),
  every branch, a LINK/UNLK test with the stack in RAM, on a device and in a bus-error
  window, and 12,000 random programs over eight seeds match the interpreter. Benchmark:
  same picture and end state; 63.8% compiled (was 56.5%); 9.90-10.24 s against
  12.05-12.48 s interpreted in the same session. A 1.5-billion-instruction run (120 guest
  seconds) also ends identically with and without `--jit`.
- **Indexed operands, brief format.** (d8,An,Xn) and (d8,PC,Xn) with a brief extension
  word (index Dn or An, word or long, scale 1-8) as sources of MOVE, the ALU `<ea>,Dn`
  forms, ADDA/SUBA/CMPA and TST, as MOVE destinations (not after an (An)+/-(An) source,
  whose register update is still pending), and for LEA, JSR and JMP. A 68020 full-format
  word is left to the interpreter: the block ends before that instruction (the cache now
  keeps whatever prefix of the gathered words the compiler took). The random tests, whose
  extension words are partly random and so partly full format, match on eight seeds.
  Benchmark: same picture and end state; 65.9% compiled (was 63.8%); 9.65-9.68 s against
  11.90-12.00 s interpreted.
- **Results to memory and PEA.** OR/SUB/EOR/AND/ADD Dn,<ea> and ADDQ/SUBQ #n,<ea> on
  (An), (An)+, -(An), (d16,An), (d8,An,Xn), (xxx).W and (xxx).L: address and update, read,
  result, write, then the address register and the condition codes (computed before the
  write, set only after it, so a faulting write leaves CCR as it was). PEA with every
  control mode. The random test (which draws them), the MMU test with a held-back store
  (now also for ADDQ.L #1,(A0)) and all 281 M68K tests pass. Benchmark: same picture and
  end state; 66.8% compiled; 9.62-9.65 s against 11.87-11.91 s interpreted.
- **Immediates to memory and Scc Dn.** ORI/ANDI/SUBI/ADDI/EORI #data,<ea> on memory (the
  immediate words read before the operand's, as the interpreter does), CMPI #data,<ea> on
  memory and PC-relative operands, and Scc on a data register (the low byte all ones or
  zero, CCR kept). All 7,121 register-only opcodes, the random tests on eight seeds and
  all 281 M68K tests match. Benchmark: same picture and end state; 67.1% compiled;
  9.59-9.66 s against 11.96-11.98 s interpreted. The gain is small: what is left of the
  interpreter's share is spread thin over many kinds of instruction.
- **MOVEM.** Registers to (An), -(An), (d16,An), (d8,An,Xn) and absolute addresses;
  memory ((An), (An)+, (d16,An), (d8,An,Xn), absolute, PC-relative) to registers, words
  sign-extended. The interpreter works on a copy of the processor, so a fault part-way
  leaves every register as it was: compiled loads wait in 16 scratch words of the register
  block until all are done, stores take the registers as they were, and (An)+/-(An) write
  the address register last. A MOVEM test with the list faulting part-way (stores and
  loads), on a device and in RAM matches the interpreter, and fails if loads go straight to
  the registers; the random tests on eight seeds and all 282 M68K tests pass. Benchmark:
  same picture and end state; 68.3% compiled; 9.60-9.97 s against 11.94-12.35 s
  interpreted. A store whose fault the 68040 holds back is left to the interpreter, which
  makes the whole MOVEM again: stores before it into a device are then made twice.
- **Full-format indexed operands, all register shifts and rotates, CMPM, MUL, bit operations
  on memory** (M68K 86e4c2d). OPENSTEP 4.2 is now checked alongside NeXTSTEP 3.3: both,
  windowless from `boot/` (`openstep42-hd.img`, 1.2 billion instructions; `nextstep33-hd.img`,
  600 million), end with the same registers, PC and screenshot with and without `--jit`.
  Compiled share 69.6% (OPENSTEP) and 69.7% (NeXTSTEP); instructions still sent to the
  interpreter one at a time fell from 93.6 to 58.7 million (OPENSTEP) and 43.2 to 34.9
  million (NeXTSTEP). What is left, largest first: the copy loops the interpreter runs in
  bulk (DBF with MOVE.L (Ay)+,(Ax)+ / Dy,(Ax)+), MOVEC, MOVE from/to SR, MOVES, bit fields,
  DIVL, ADDX, RTE, and compiled instructions standing alone between interpreted ones.
- **Coverage 99% on both systems** (M68K fee3fa6, f265100 and the commit after them).
  Copy-loop instructions start blocks again (their loops stay in compiled code); blocks of
  one instruction; blocks stop exactly at the run's limit, so they run in short batches
  too; MOVE to/from SR, ORI/ANDI/EORI to SR and MOVEC reads compiled; and an instruction a
  block does not compile, after one it does, is run through the interpreter's own
  `execute` from the block, which then ends (counted apart: "run by the interpreter from a
  block"). Of the instructions the CPU executes (idle skipping and host routines execute
  none) on the boot checks: NeXTSTEP 3.3, 448.6 million compiled, 3.2 million through the
  interpreter from a block, 1.2 million interpreted one at a time: 99.0% compiled;
  OPENSTEP 4.2, 888.2 million, 4.7 million, 1.1 million: 99.3%. Both end with the same
  registers, PC and screenshot as without `--jit`. Not compiled: MOVES, bit fields, FPU,
  DIVx, ADDX/SUBX, MOVEC writes, RTE and the like.
- **Known limit:** a store into a running block's later instructions through another address
  of the same memory (an alias, or a second MMU mapping) is seen only after the block ends,
  as with the 68040's own instruction cache.
- **Chaining and direct memory, back and on with the JIT** (M68K 50f53ea, 520ab8e; MacXT
  6eb323a). A block that ends where a block on an unchanged page is already compiled goes
  straight into it, its registers kept in the register block; a miss costs a table compare,
  nothing is fetched or compiled (what made the first try slower). Loads and stores to plain
  main memory (`NeXTBus.directMemory`) go to its bytes and page counters from compiled code,
  through a 64-entry table of pages an access through the bus has shown to be RAM. Both are
  host shortcuts the guest cannot see, so they come with `--jit` whatever `--efficiency`
  says. The NeXTSTEP 3.3 benchmark below at the default efficiency (`060`, so a 68040 does
  no delay-loop pass-over): 3.9 s to 2.4 s user time.
- **More compiled, fewer recompiles** (M68K d4b10a7, cfb83fe, facc948, c114d6d, 63814b8): an
  instruction cut off by the end of a block's 32 words ends the block instead of being
  interpreted; bit fields with immediate offset and width; MOVES (the access made by the
  helper in the SFC/DFC space, never through the direct table); DIVU.L/DIVS.L (a zero
  divisor leaves the block for the interpreter's trap); ADDX/SUBX Dy,Dx; NOT, NEG and TAS
  of memory; CLR (d8,An,Xn). An address with nothing to compile keeps its first word, so it
  is not compiled again on every visit (recompiles 15.6k to 8.4k). The lookup reads only
  the slot; compiling makes no arrays of its own. Interpreted from blocks: 3.7 million to
  about 0.4 million.
- **Host overhead in the machine loop** (MacXT 4aada59, af4d386, 23b25b1): single steps go
  through `run` with a count of 1 (no copy of the processor for simple instructions); the
  delay-loop check reads RAM in place; a real delay-loop pass runs as one batch of 26.

Benchmark for the entries above: `--windowless --jit --clock 1800000000 --instructions
375000000`, NeXTSTEP 3.3 from a clone of `boot/nextstep33-hd.img`, Rev 2.5 v66 ROM; the end
registers (68040 and 68060) and screenshot must not change, and old and new builds are
timed alternately. Efficient 68040 (`--efficiency all`): about 2.65 s to 2.1 s over these
steps. What is left is mostly device timing: while the SCSI chip is busy every instruction
is a single step (about 7.6 million in the boot) because device time moves on after each
one, and changing that changes what the guest sees.

## Next

1. A block cache in M68K keyed by host address and guest PC, checked with the page counter
   and epoch, whose blocks at first only call the interpreter for each instruction; the
   batch loop in `MC68040.run` tries a block before interpreting. Compare boots with and
   without it, picture for picture.
2. Cheaper block entry and exit (68K registers kept in host registers within a block, the
   register copy in and out of `MC68040` avoided), now that the interpreted share is
   spread thin; bit operations on memory if they show up in a new count. Chaining only pays
   once the next block is known at compile time (a direct link patched in the code), not
   looked up again from Swift. Then Bcc/DBcc
   ending or looping a block, and memory operands for the other instructions (CMP, TST,
   ADD, SUB, AND, OR, CLR on (An) and the rest).
3. Condition codes kept in the host's flags within a block (the host's carry after a
   subtract is the inverse of the 68K's; X is kept apart).
4. ~~A menu switch for the compiler, remembered with the setup.~~ Done: Boot > Compiled 68040
   Code (JIT), saved with the machine (`MachineSetup.jit`), off by default, applied at the next
   Start; off on a Mac that is not Apple silicon.
