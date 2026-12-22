// When to look at the chip and the host's network again. All of it is MacXT's own: frames move at
// once here, and the passes are spaced so that no more arrive than a wire of the chosen speed
// could carry. Times are microseconds. CLEANROOM_SPEC.md, 3.8.

struct Pacing {
    var megabitsPerSecond = 10

    /// How long a quiet link goes unlooked at, unless a frame lasts longer; and how long a fast
    /// link waits for the guest to give it receive buffers.
    private static let patience = 500
    private var interval = Pacing.patience
    /// When a fast link was first found with no buffers.
    private var waitingSince: UInt64?

    mutating func reset() {
        interval = Self.patience
        waitingSince = nil
    }

    /// What a frame takes on the wire, with the eight bytes before it and the twelve byte times
    /// of silence after it.
    func wireTime(_ bytes: Int) -> Int { max(1, (bytes + 20) * 8 / megabitsPerSecond) }

    /// From one look to the next while frames come: the time of the longest.
    var pace: Int { wireTime(1518) }

    /// Whether to ask the network for frames. A fast link is not emptied into a channel that has
    /// no buffers ready until it has waited a while.
    mutating func mayLook(now: UInt64, buffersReady: Bool) -> Bool {
        if megabitsPerSecond > 10 && !buffersReady {
            let start = waitingSince ?? now
            waitingSince = start
            if now &- start < UInt64(Self.patience) { return false }
        }
        waitingSince = nil
        return true
    }

    /// The time to the next pass: soon after one that moved something, then less and less often.
    mutating func rest(after moved: Bool, now: UInt64) -> Int {
        interval = moved ? pace : min(max(pace, Self.patience), interval * 2)
        guard let waitingSince else { return interval }
        return max(interval, Self.patience - Int(now &- waitingSince))
    }
}
