// Guest loops the 68040 runs as host code (M68K's `M68KHostRoutines`): each is recognised
// by its exact instruction words in guest memory and leaves the processor, memory and the
// bus's write counts as the instructions themselves would.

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

    func claims(_ opcode: UInt16) -> Bool { opcode == 0x36C0 }

    /// Whole passes of the loop only, and none at all unless the four words are on one page
    /// (so that reading them settles nothing the first pass would not), A3 is even and the
    /// pass would not write over the loop. Each write goes through `memory`, so it is
    /// translated, counted and seen by the devices as the MOVE.W's write would be; the
    /// processor is brought up to date before an error leaves.
    func run<Memory: M68KBus>(_ cpu: inout MC68040, opcode: UInt16, memory: inout Memory,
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
            try memory.writeWord(value, at: target)
            target &+= 2
            if memory.needsAttention {
                // The machine is to hear of this write before the next instruction: stop after
                // the MOVE.W, with its flags.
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
