// Keeping the guest's time to the Mac's. From CLEANROOM_SPEC.md, 5.2.
// Manual: none; how fast an emulated machine may go is MacXT's own policy.

/// When the emulation thread runs and when it sleeps, as a value: it is told what passed, in seconds,
/// and never looks at a clock.
///
/// A guest works as fast as the Mac allows, and rests as long as it would. The emulated processor
/// passes over its idle loop in no time, so after some rest the guest is *ahead*, and the thread
/// sleeps until the Mac has caught up. To sleep seldom it lets the guest get well ahead first.
/// What the guest is ahead is also what an answer would come late by; so when something comes in
/// for it, a key or a packet, the thread is woken and may go on ahead a little more, until the
/// guest has had its next look at things. And while the guest waits for an answer from the network,
/// it is not let ahead: what it rests before the answer is there, it waits for in vain.
struct GuestPace {
    enum Way {
        case free
        /// Sound is played or recorded: work, too, takes its time.
        case exact
        /// The disk was used: rest was waiting for that, and the disk is as fast as the Mac.
        case disk
    }

    /// How far ahead the guest gets before the thread sleeps: with a still picture; while the picture
    /// moves, less than one of the guest's 68 frames a second, so that none is passed over; and
    /// with sound.
    static let stillLead = 0.012, movingLead = 0.004, exactLead = 0.004
    /// Woken, the guest may go on for one frame of its display, at which it looks at the mouse, and
    /// for the drawing that follows, as long as it is no further ahead than this.
    static let answer = 1.0 / 68 + 0.003, longestLead = 0.034
    /// How late the thread may wake without the guest losing time by it.
    private static let mostBehind = 0.03
    /// So long after the guest sent something it may be waiting for the answer, and then gets no
    /// further ahead than this.
    static let patience = 0.05, waitingLead = 0.0003
    /// Time gained by working faster than the real machine is given back while the guest rests, by
    /// resting an eighth longer. A guest with little to do so keeps the Mac's time; one that is busy
    /// is not held up. More than a second is never given back. Time lost is made up likewise.
    private static let giveBack = 0.125, mostGained = 1.0, mostLost = 0.1

    /// The Mac's time at which the guest's present is due.
    private(set) var due = 0.0
    private var gained = 0.0
    private var wasExact = false
    /// What may still pass before the thread sleeps again, after a call.
    private var answering = 0.0
    /// A frame came: the guest sees to it until it rests.
    private var receiving = false, received = 0.0
    private var waiting = 0.0
    var isWaiting: Bool { waiting > 0 }
    /// Guest seconds since the last two pictures.
    private var sincePicture = 1.0, moving = 0.0

    /// The guest went on by `guest` seconds, `rest` of them idle, from `start` to `now`.
    mutating func passed(_ guest: Double, rest: Double, from start: Double, to now: Double, _ way: Way) {
        sincePicture += guest
        moving = max(0, moving - guest)
        answering = max(0, answering - guest)
        waiting = max(0, waiting - guest)
        if receiving, received >= 0.001, rest > guest / 2 { receiving = false }
        received += guest
        switch way {
        case .exact:
            if !wasExact { due = max(due, start) }
            due = max(due + guest, now - Self.mostBehind)
        case .disk:
            due = min(due, now)
        case .free:
            // Work takes what it takes: only the rest is waited for.
            let took = now - start
            gained = max(-Self.mostLost, min(Self.mostGained, gained + guest - rest - took))
            let most = rest * Self.giveBack, back = max(-most, min(most, gained))
            gained -= back
            due = max(due + took, now - Self.mostBehind) + rest + back
        }
        wasExact = way == .exact
    }

    /// Two pictures close together: something moves.
    mutating func showed() {
        if sincePicture < 0.1 { moving = 0.25 }
        sincePicture = 0
    }

    /// The user did something, or something else was asked for.
    mutating func called() { if !wasExact { answering = Self.answer } }

    /// A frame came in from the network.
    mutating func frameArrived() { if !wasExact { (receiving, received) = (true, 0) } }

    /// The guest sent a frame.
    mutating func frameSent() { waiting = Self.patience }

    /// Whether the thread is to sleep now: until `due`, unless it is called.
    func sleeps(at now: Double) -> Bool {
        let ahead = due - now
        if answering > 0 || receiving, ahead < Self.longestLead { return false }
        return ahead >= (wasExact ? Self.exactLead : waiting > 0 ? Self.waitingLead : moving > 0 ? Self.movingLead : Self.stillLead)
    }

    /// From when on a call wakes the thread; nil: not at all.
    var wakesFrom: Double? { wasExact ? nil : due - Self.longestLead }

    /// Time stood still meanwhile: the machine was paused, or reset.
    mutating func restart(at now: Double) { self = GuestPace(); due = now }
}
