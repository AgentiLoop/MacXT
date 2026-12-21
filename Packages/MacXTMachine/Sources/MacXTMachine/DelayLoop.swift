// Fast-forward of the NeXTSTEP kernel's microsecond delay loop, part of the efficiency mode.
// Manual: none for the loop, which is the kernel's own code as found in guest memory
//   (NeXTSTEP 3.3, boot/nextstep33-hd.img); the event counter is NeXTBus's (BoardRegisterIO).

/// The words of the loop: each pass latches and reads the event counter one byte at a time
/// (A4 the latch, A3, A2, A1 the three bytes of its 20 bits), takes the high part from memory
/// at A5, fixes the carry at bit 19, subtracts the start in D4 and loops while D5 + 1 is above
/// the time passed:
///
///     move.l (a5),d2 / move.b (a4),d0 / move.b (a3),d0 / move.b d0,d3 / move.l d3,d1
///     swap d1 / clr.w d1 / move.b (a2),d0 / andi.l #$ff,d0 / asl.l #8,d0 / or.l d0,d1
///     move.b (a1),d0 / andi.l #$ff,d0 / or.l d0,d1 / andi.l #$fffff,d1 / move.l d2,d0
///     eor.l d1,d0 / btst #19,d0 / beq.s +6 / addi.l #$80000,d2 / move.l d2,d0 / or.l d1,d0
///     sub.l d4,d0 / movea.l d5,a0 / addq.w #1,a0 / cmpa.l d0,a0 / bhi.s top
///
/// Every register a pass reads is written earlier in the same pass, or is constant (D4, D5,
/// A1–A5); it writes no memory, and its device reads change nothing but the counter's latch,
/// which the next pass sets again. Its exit is monotonic in time. So passes that certainly do
/// not exit can be passed over by moving device time on, and the pass run after them leaves
/// the processor exactly as running all of them would.
enum DelayLoop {
    static let words: [UInt16] = [
        0x2415, 0x1014, 0x1013, 0x1600, 0x2203, 0x4841, 0x4241, 0x1012, 0x0280, 0x0000, 0x00FF,
        0xE180, 0x8280, 0x1011, 0x0280, 0x0000, 0x00FF, 0x8280, 0x0281, 0x000F, 0xFFFF, 0x2002,
        0xB380, 0x0800, 0x0013, 0x6706, 0x0682, 0x0008, 0x0000, 0x2002, 0x8081, 0x9084, 0x2045,
        0x5248, 0xB1C0, 0x62B8,
    ]
    /// Instructions in a pass: 26 when bit 19 of the counter agrees with the high part, 27
    /// when the carry is added.
    static let longestPass = 27

    /// Whether a pass reading counter value `counter` (20 bits) goes round again.
    static func continues(counter: UInt32, high: UInt32, start: UInt32, limit: UInt32) -> Bool {
        var high = high
        if (high ^ counter) & 0x8_0000 != 0 { high &+= 0x8_0000 }
        return limit &+ 1 > (high | counter) &- start
    }
}

extension NeXTMachine {
    /// Whether the first `count` words of the loop stand at `address` in RAM, when the address
    /// is plain kernel memory (the kernel's text is mapped one to one). Read in place: this is
    /// asked before every batch.
    private func ramHoldsLoop(at address: UInt32, count: Int = DelayLoop.words.count) -> Bool {
        guard address >= NeXTBus.ramBase else { return false }
        let at = Int(address &- NeXTBus.ramBase)
        return bus.ram.withUnsafeBufferPointer { ram in
            if let mapped = bus.ramBanks.index(offset: at, count: count * 2) {
                for index in 0..<count where UInt16(ram[mapped + 2 * index]) << 8 | UInt16(ram[mapped + 2 * index + 1]) != DelayLoop.words[index] {
                    return false
                }
                return true
            }
            for index in 0..<count {
                guard let high = bus.ramBanks.index(offset: at + 2 * index),
                      let low = bus.ramBanks.index(offset: at + 2 * index + 1),
                      UInt16(ram[high]) << 8 | UInt16(ram[low]) == DelayLoop.words[index] else { return false }
            }
            return true
        }
    }

    private func ramLong(at address: UInt32) -> UInt32? {
        guard address >= NeXTBus.ramBase else { return nil }
        let at = Int(address &- NeXTBus.ramBase)
        return bus.ram.withUnsafeBufferPointer { ram in
            if let mapped = bus.ramBanks.index(offset: at, count: 4) {
                return UInt32(ram[mapped]) << 24 | UInt32(ram[mapped + 1]) << 16 | UInt32(ram[mapped + 2]) << 8 | UInt32(ram[mapped + 3])
            }
            var value: UInt32 = 0
            for offset in 0..<4 {
                guard let mapped = bus.ramBanks.index(offset: at + offset) else { return nil }
                value = value << 8 | UInt32(ram[mapped])
            }
            return value
        }
    }

    /// Whether the processor stands at the top of the kernel's delay loop.
    private func atDelayLoopTop() -> Bool {
        let pc = cpu.programCounter
        if pc == delayLoopTop { return ramHoldsLoop(at: pc) }
        guard cpu.m68040.statusRegister & 0x2000 != 0, ramHoldsLoop(at: pc, count: 2), ramHoldsLoop(at: pc) else { return false }
        delayLoopTop = pc
        return true
    }

    /// Runs one pass of the delay loop for real, from its top back to it: the instructions run,
    /// and whether the pass came back to the top without writing memory, touching a device that
    /// matters or changing the mode.
    /// A pass is 26 or 27 instructions of straight code from the top (only the carry branch
    /// differs), so it runs as one batch of 26 and, unless that is back at the top, one more.
    private func runDelayPass() throws -> (instructions: Int, completed: Bool) {
        let top = cpu.programCounter
        let writes = bus.memoryWrites
        let status = cpu.m68040.statusRegister & 0x2700
        var count = 0
        for length in [DelayLoop.longestPass - 1, 1] {
            let ran = try executeBatch(length)
            count += ran
            guard ran == length, !bus.needsAttention, bus.memoryWrites == writes,
                  cpu.m68040.statusRegister & 0x2700 == status else { return (count, false) }
            if cpu.programCounter == top { return (count, true) }
        }
        return (count, false)
    }

    /// Runs the processor up to the loop's top when it stands inside the loop (a batch ends at
    /// a device's deadline, mostly in the middle of a pass): the instructions run, and whether
    /// it got there without leaving the loop.
    private func runToDelayLoopTop() throws -> (instructions: Int, atTop: Bool) {
        guard let top = delayLoopTop else { return (0, false) }
        let offset = cpu.programCounter &- top
        if offset == 0 { return (0, true) }
        guard offset < UInt32(DelayLoop.words.count * 2) else { return (0, false) }
        var count = 0
        while count < DelayLoop.longestPass {
            let step = try executeBatch(1)
            count += step
            guard step == 1, !bus.needsAttention else { return (count, false) }
            if cpu.programCounter == top { return (count, true) }
            if cpu.programCounter &- top >= UInt32(DelayLoop.words.count * 2) { return (count, false) }
        }
        return (count, false)
    }

    /// Passes over delay-loop passes that cannot end the loop, within `length` instructions
    /// that no device needs. Returns the instructions consumed, 0 when the processor is not in
    /// the loop. Every instruction consumed is either run or passed over as device time.
    func passOverDelayLoop(within length: Int) throws -> Int {
        guard length >= 4 * DelayLoop.longestPass else { return 0 }
        let (approach, reachedTop) = try runToDelayLoopTop()
        if approach > 0 {
            guard reachedTop, length - approach >= 4 * DelayLoop.longestPass else { return approach }
            return approach + (try passOverDelayLoop(within: length - approach))
        }
        guard atDelayLoopTop() else { return 0 }
        // A real pass first: it shows the pass's length and that A1–A4 read the counter.
        let (pass, completed) = try runDelayPass()
        var consumed = pass
        guard completed else { return consumed }
        let core = cpu.m68040
        let counterRead = core[data: 1]
        guard counterRead == bus.eventCounterLatch, counterRead >> 20 == 0,
              let high = ramLong(at: core[address: 5]) else { return consumed }
        let start = core[data: 4], limit = core[data: 5]
        // Leave room for the pass run after the ones passed over.
        let room = length - consumed - 2 * DelayLoop.longestPass
        guard room > 0 else { return consumed }
        let clocks = bus.clocksPerInstructionInUse, megahertz = bus.baseCPUFrequencyMHz
        let now = bus.deviceMicroseconds
        // The pass just run took the carry branch of the counter it read: passes over the same
        // half of the counter's range take the same branch and have the same length.
        guard (UInt64(counterRead) ^ now) & 0x8_0000 == 0 else { return consumed }
        // The counter the last read of the pass after `passes` skipped ones would see, at the
        // latest (one microsecond of slack for rounding).
        func counterAfter(_ passes: Int) -> UInt64 {
            let instructions = (passes + 1) * pass
            return now + UInt64((instructions * clocks + megahertz - 1) / megahertz) + 1
        }
        func safe(_ passes: Int) -> Bool {
            let later = counterAfter(passes)
            // Still in the same 2^19 microseconds: the same carry branch, and no wrap of the 20 bits.
            guard later >> 19 == now >> 19 else { return false }
            return DelayLoop.continues(counter: UInt32(truncatingIfNeeded: later) & 0xF_FFFF, high: high,
                                       start: start, limit: limit)
        }
        var low = 0, highest = room / pass
        guard highest >= 2, safe(1) else { return consumed }
        while low < highest {
            let middle = (low + highest + 1) / 2
            if safe(middle) { low = middle } else { highest = middle - 1 }
        }
        guard low >= 2 else { return consumed }
        let skip = low * pass
        try passOverAsRest(skip)
        delayInstructionsPassed += skip
        consumed += skip
        // The pass after them, for real: it leaves every register as all of them would.
        return consumed + (try runDelayPass()).instructions
    }
}
