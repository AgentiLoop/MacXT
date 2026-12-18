// Display and main-thread liveness from CLEANROOM_II.md, sections 4.7–4.8.
// Manual: none; Mac-side diagnostics, no hardware modelled.
public struct DisplayWatchdog {
    public enum Event: Equatable {
        case frozen, unseen
        case recovered(after: Double)
    }
    public static let patience = 5.0
    private var began: Double?
    private var stretch = 0.0
    private var visible = false
    private var reported = false
    private var reportedAny = false
    public init() {}
    public mutating func check(behind: Bool, inSight: Bool, now: Double) -> Event? {
        guard behind else {
            let event: Event? = began.flatMap { reportedAny ? .recovered(after: now - $0) : nil }
            self = Self()
            return event
        }
        if began == nil {
            began = now
            stretch = now
            visible = inSight
            return nil
        }
        if visible != inSight {
            visible = inSight
            stretch = now
            reported = false
            return nil
        }
        guard !reported, now - stretch >= Self.patience else { return nil }
        reported = true
        reportedAny = true
        return inSight ? .frozen : .unseen
    }
}

public struct MainThreadPulse {
    public enum Step: Equatable {
        case ask, wait
        case silent(Double)
    }
    private var pending: Double?
    private var reported = false
    public init() {}
    public mutating func tick(now: Double) -> Step {
        guard let pending else {
            self.pending = now
            return .ask
        }
        guard !reported, now - pending >= 5 else { return .wait }
        reported = true
        return .silent(now - pending)
    }
    public mutating func answered(now: Double) -> Double? {
        defer { pending = nil; reported = false }
        return pending.flatMap { reported ? now - $0 : nil }
    }
}
