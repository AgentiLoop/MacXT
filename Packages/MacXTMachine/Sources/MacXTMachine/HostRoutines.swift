// Guest loops the 68040 runs as host code (M68K's `M68KHostRoutines`): each is recognised
// by its exact instruction words in guest memory and leaves the processor, memory and the
// bus's write counts as the instructions themselves would. From CLEANROOM_SPEC.md 3.12.
// Manual: M68000 Family Programmer's Reference Manual (M68000PM/AD), section 4: MOVE, SUBQ
//   (to an address register: all 32 bits, no condition codes), TST, SUBI and Bcc (NE, GE), for
//   what each instruction does to the registers and the condition codes. Which loops are
//   replaced, and when, is MacXT's own.

import M68K

/// The routines a NeXT machine runs on the host.
struct HostRoutines: M68KHostRoutines {
    /// The window server's 16-bit pixel loop: one pixel of a run each time round.
    ///
    ///     loop: MOVE.W D0,(A3)+    36C0
    ///           SUBQ.W #1,A1       5349
    ///           TST.L  A1          4A89
    ///           BNE.B  loop        66F8
    ///
    /// It was 65% of the PC samples of a window drag on OPENSTEP 4.2 (in an RLE decoder at
    /// $8E6C2 of the window server).
    static let pixelLoop: [UInt16] = [0x36C0, 0x5349, 0x4A89, 0x66F8]

    /// The unrolled long copy of `bcopy` (40 copies on the OPENSTEP 4.2 disk, kernel and
    /// libraries), entered through a jump table into its eight moves:
    ///
    ///     loop: MOVE.L (A0)+,(A1)+  ×8   22D8 …
    ///           SUBI.L #32,D0            0480 0000 0020
    ///           BGE.B  loop              6CE8
    static let copyLoop: [UInt16] = [UInt16](repeating: 0x22D8, count: 8) + [0x0480, 0x0000, 0x0020, 0x6CE8]

    func claims(_ opcode: UInt16) -> Bool { opcode == 0x36C0 || opcode == 0x22D8 }

    func run<Memory: M68KBus>(_ cpu: inout MC68040, opcode: UInt16, memory: inout Memory,
                              limit: Int, executed: inout Int) throws -> Bool {
        opcode == 0x36C0
            ? try runPixelLoop(&cpu, memory: &memory, limit: limit, executed: &executed)
            : try runCopyLoop(&cpu, memory: &memory, limit: limit, executed: &executed)
    }

    private func holds<Memory: M68KBus>(_ words: [UInt16], at head: UInt32,
                                        memory: inout Memory) -> Bool {
        for (index, word) in words.enumerated() {
            guard (try? memory.readWord(at: head &+ UInt32(index * 2))) == word else { return false }
        }
        return true
    }

    /// Whole passes only, from the loop's first move, with the twelve words on one page, A0
    /// and A1 long-aligned (where each move is one long access; unaligned ones are split
    /// into words) and no pass writing over them. Every long is read and written through `memory` in the
    /// moves' order; an access that throws leaves the processor at that move, as it was
    /// before it, and a write that wants attention stops the routine after its move.
    private func runCopyLoop<Memory: M68KBus>(_ cpu: inout MC68040, memory: inout Memory,
                                              limit: Int, executed: inout Int) throws -> Bool {
        let head = cpu.programCounter
        guard limit >= 10, head & 0xFFF <= 0xFE8 else { return false }
        // The tail first: a move that is not the loop's first fails here at once.
        for index in [8, 11, 9, 10, 1, 2, 3, 4, 5, 6, 7] {
            guard (try? memory.readWord(at: head &+ UInt32(index * 2))) == Self.copyLoop[index] else { return false }
        }
        var source = cpu[address: 0], target = cpu[address: 1], done = 0
        guard (source | target) & 3 == 0 else { return false }
        // X and the system byte stay through the moves.
        var status = cpu.statusRegister
        var at = head
        defer {
            cpu[address: 0] = source
            cpu[address: 1] = target
            cpu.statusRegister = status
            cpu.programCounter = at
            executed += done
        }
        while limit - done >= 10, target &- head >= 24, head &- target >= 32 {
            for move in 0..<8 {
                at = head &+ UInt32(move * 2)
                memory.runProgress(executed + done)
                let version = memory.codeVersion(at: head)
                let value = try memory.longRead(at: source)
                try memory.writeLong(value, at: target)
                source &+= 4
                target &+= 4
                done += 1
                status = status & 0xFFF0 | (value & 0x8000_0000 != 0 ? 8 : 0) | (value == 0 ? 4 : 0)
                // Different guest addresses can still share the loop's RAM through an alias.
                if memory.needsAttention
                    || ((version == nil || memory.codeVersion(at: head) != version)
                        && !holds(Self.copyLoop, at: head, memory: &memory)) {
                    at = head &+ UInt32(move * 2 + 2)
                    return true
                }
            }
            let count = cpu[data: 0]
            let left = count &- 32
            cpu[data: 0] = left
            let borrow = count < 32
            let overflow = (count ^ 32) & (count ^ left) & 0x8000_0000 != 0
            status = status & 0xFFE0 | (borrow ? 0x11 : 0) | (left & 0x8000_0000 != 0 ? 8 : 0)
                | (left == 0 ? 4 : 0) | (overflow ? 2 : 0)
            done += 2
            // BGE: taken while N equals V.
            if (left & 0x8000_0000 != 0) != overflow {
                at = head &+ 24
                return true
            }
            at = head
        }
        return done > 0
    }

    /// Whole passes of the loop only, and none at all unless the four words are on one page
    /// (so that reading them settles nothing the first pass would not), A3 is even and the
    /// pass would not write over the loop. Each write goes through `memory`, so it is
    /// translated, counted and seen by the devices as the MOVE.W's write would be; the
    /// processor is brought up to date before an error leaves.
    private func runPixelLoop<Memory: M68KBus>(_ cpu: inout MC68040, memory: inout Memory,
                                               limit: Int, executed: inout Int) throws -> Bool {
        let head = cpu.programCounter
        guard limit >= 4, head & 0xFFF <= 0xFF8, cpu[address: 3] & 1 == 0,
              (try? memory.readWord(at: head &+ 2)) == 0x5349,
              (try? memory.readWord(at: head &+ 4)) == 0x4A89,
              (try? memory.readWord(at: head &+ 6)) == 0x66F8 else { return false }
        let value = UInt16(truncatingIfNeeded: cpu[data: 0])
        // X and the system byte stay; TST.L A1 sets N and Z and clears V and C.
        let kept = cpu.statusRegister & 0xFFF0
        var target = cpu[address: 3], count = cpu[address: 1], done = 0
        defer {
            cpu[address: 3] = target
            cpu[address: 1] = count
            executed += done
        }
        while limit - done >= 4, target &- head >= 8 {
            memory.runProgress(executed + done)
            let version = memory.codeVersion(at: head)
            try memory.writeWord(value, at: target)
            target &+= 2
            if memory.needsAttention
                || ((version == nil || memory.codeVersion(at: head) != version)
                    && !holds(Self.pixelLoop, at: head, memory: &memory)) {
                // Stop after the MOVE.W, with its flags, if the bus needs attention or an
                // alias changed the instructions the host routine would otherwise skip.
                cpu.programCounter = head &+ 2
                cpu.statusRegister = kept | (value & 0x8000 != 0 ? 8 : 0) | (value == 0 ? 4 : 0)
                done += 1
                return true
            }
            count &-= 1
            done += 4
            cpu.statusRegister = kept | (count & 0x8000_0000 != 0 ? 8 : 0) | (count == 0 ? 4 : 0)
            if count == 0 {
                cpu.programCounter = head &+ 8
                break
            }
        }
        return done > 0
    }
}
