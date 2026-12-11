// Legacy extraction from MacXT; see EXTRACTION.json.

/// Decides when a picture that stands still is worth a report. Asked once a second by a
/// timer that does not depend on drawing, with `behind` true while the machine has a
/// picture to show and no frame was presented since the last time.
public struct DisplayWatchdog {
    public init() {}

    public enum Event: Equatable {
        /// Nothing was presented for `patience` seconds with the window in sight.
        case frozen
        /// The same with the window out of sight or its display asleep.
        case unseen
        /// Pictures are presented again, so many seconds after the first was not.
        case recovered(after: Double)
    }

    public static let patience = 5.0
    private var behindSince: Double?
    private var stateSince = 0.0
    private var inSight = false
    // Told of the state it is in now, and of any since it fell behind.
    private var told = false
    private var toldAny = false

    public mutating func check(behind: Bool, inSight: Bool, now: Double) -> Event? {
        guard behind else {
            defer { behindSince = nil; toldAny = false }
            if let behindSince, toldAny { return .recovered(after: now - behindSince) }
            return nil
        }
        if behindSince == nil || inSight != self.inSight {
            if behindSince == nil { behindSince = now }
            self.inSight = inSight
            stateSince = now
            told = false
            return nil
        }
        guard !told, now - stateSince >= Self.patience else { return nil }
        told = true
        toldAny = true
        return inSight ? .frozen : .unseen
    }
}

/// Decides when a main thread that does not answer is worth a report: asked once a
/// second from another thread, it is silent when one question waited `patience` seconds.
public struct MainThreadPulse {
    public init() {}

    public enum Step: Equatable { case ask, wait, silent(Double) }
    private var asked: Double?
    private var told = false

    public mutating func tick(now: Double) -> Step {
        guard let asked else { self.asked = now; return .ask }
        guard !told, now - asked >= DisplayWatchdog.patience else { return .wait }
        told = true
        return .silent(now - asked)
    }

    /// The main thread answered. The result is how long that took, if it was reported.
    public mutating func answered(now: Double) -> Double? {
        defer { asked = nil; told = false }
        return told ? asked.map { now - $0 } : nil
    }
}
