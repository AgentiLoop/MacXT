// The guest's wait loops, passed over without being run and without a trace of it.
// From CLEANROOM_SPEC.md 3.8.7.
// Manual: none; MacXT's own.

import M68K

/// A loop the processor goes round while memory stays as it is: the kernel's idle loop, or a
/// program that polls a word an interrupt will change.
///
/// After each lap the processor is in the very state it was in before it. So the loop is a clock
/// face with the state at each of its positions written on it once, and to pass any number of
/// instructions is to move the hand: a division, and a copy of the state it points at. The
/// processor is then exactly where it would be had it run.
struct WaitLoop {
    /// The processor before each instruction of a lap.
    fileprivate let face: [MC68040]
    fileprivate var hand = 0
    /// Memory as the loop was found in it. Any change since may be what the loop waits for.
    fileprivate let memory: NeXTBus.Changes
}

/// Finds wait loops: when to look for one, and the one the processor is in.
struct WaitLoopFinder {
    /// The longest lap looked for, in instructions.
    static let longestLap = 64
    /// Instructions without a store or a device access before the first look, and at most.
    private static let firstLook = 256, lastLook = 65_536

    fileprivate var loop: WaitLoop?
    private var calmInstructions = 0
    private var calmNeeded = WaitLoopFinder.firstLook

    /// Where the instructions of the last loop found lie. After an interrupt the guest is mostly
    /// back in the loop it was taken from: seen there, it is looked at without more ado.
    private var haunt: [UInt32] = []

    func isLikely(at pc: UInt32) -> Bool { calmInstructions >= calmNeeded || haunt.contains(pc) }
    /// Calm instructions to go before the next look; at least 1.
    var shortfall: Int { max(1, calmNeeded - calmInstructions) }

    /// The processor runs or is given an interrupt: it is no longer known to be in the loop.
    mutating func forget() { loop = nil }

    mutating func ran(_ count: Int, calmly: Bool) { calmInstructions = calmly ? calmInstructions + count : 0 }

    fileprivate mutating func found(_ loop: WaitLoop) {
        self.loop = loop
        calmNeeded = Self.firstLook
        haunt = loop.face.map(\.programCounter)
    }

    /// Not a loop: look again only after twice as long.
    fileprivate mutating func foundNone() {
        calmInstructions = 0
        // Not even where there was one: that costs nothing but the short cut.
        if haunt.isEmpty { calmNeeded = min(calmNeeded * 2, Self.lastLook) } else { haunt = [] }
    }
}

extension NeXTMachine {
    /// Passes over `count` instructions if the processor is known to be in a wait loop and
    /// memory is as the loop was found in it. A device whose turn comes at the end of them may
    /// change memory: the instructions passed over had not seen that, the next ones will.
    func passOverWaitLoop(_ count: Int) throws -> Bool {
        guard var loop = waits.loop else { return false }
        guard loop.memory == bus.changes else {
            waits.forget()
            return false
        }
        try passOverAsRest(count)
        idleInstructions += count
        loop.hand = (loop.hand + count) % loop.face.count
        cpu.m68040 = loop.face[loop.hand]
        waits.loop?.hand = loop.hand
        return true
    }

    /// Supervisor and master mode and the interrupt mask: a loop that changes them lets
    /// interrupts in at some of its positions only, and is run.
    private static let modeBits: UInt16 = 0x3700

    /// Runs one instruction at a time, up to `length` or a longest lap, until the processor is
    /// back in the state it is in now; then it is in a wait loop. Answers the instructions run.
    func lookForWaitLoop(within length: Int) throws -> Int {
        let window = min(length, WaitLoopFinder.longestLap)
        let memory = bus.changes
        var face: [MC68040] = []
        face.reserveCapacity(window)
        while face.count < window {
            face.append(cpu.m68040)
            let ran = try executeBatch(1)
            guard ran == 1, !bus.needsAttention, bus.changes.madeNoAccess(since: memory),
                  cpu.m68040.statusRegister & Self.modeBits == face[0].statusRegister & Self.modeBits else {
                waits.foundNone()
                return face.count - 1 + ran
            }
            // A device stored something: that says nothing of the loop.
            if bus.changes != memory { return face.count }
            if cpu.programCounter == face[0].programCounter, cpu.m68040 == face[0] {
                waits.found(WaitLoop(face: face, memory: memory))
                return face.count
            }
        }
        // A window cut short by a device says nothing: the next one starts afresh.
        if window == WaitLoopFinder.longestLap { waits.foundNone() }
        return face.count
    }
}
