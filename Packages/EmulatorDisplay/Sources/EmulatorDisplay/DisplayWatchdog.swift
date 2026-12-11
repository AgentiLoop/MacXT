/// Watches whether the guest picture keeps reaching the screen. Asked about once a second.
public struct DisplayWatchdog {
    public enum Event: Equatable {
        case frozen, unseen
        case recovered(after: Double)
    }

    public static let patience = 5.0

    /// One stretch of standing still, split into sub-stretches by window visibility.
    private struct Stall {
        let began: Double
        var visible: Bool
        var visibilitySince: Double
        var reportedThisStretch = false
        var reportedAnything = false
    }

    private var stall: Stall?

    public init() {}

    public mutating func check(behind: Bool, inSight: Bool, now: Double) -> Event? {
        guard behind else {
            defer { stall = nil }
            guard let stall, stall.reportedAnything else { return nil }
            return .recovered(after: now - stall.began)
        }
        guard var current = stall, current.visible == inSight else {
            var fresh = stall ?? Stall(began: now, visible: inSight, visibilitySince: now)
            fresh.visible = inSight
            fresh.visibilitySince = now
            fresh.reportedThisStretch = false
            stall = fresh
            return nil
        }
        guard !current.reportedThisStretch, now - current.visibilitySince >= Self.patience else { return nil }
        current.reportedThisStretch = true
        current.reportedAnything = true
        stall = current
        return inSight ? .frozen : .unseen
    }
}

/// Measures how long the main thread takes to answer a question posted to it.
public struct MainThreadPulse {
    public enum Step: Equatable {
        case ask, wait
        case silent(Double)
    }

    private enum Question {
        case none
        case pending(since: Double, complained: Bool)
    }

    private var question = Question.none

    public init() {}

    public mutating func tick(now: Double) -> Step {
        switch question {
        case .none:
            question = .pending(since: now, complained: false)
            return .ask
        case .pending(_, true):
            return .wait
        case let .pending(since, false):
            let silence = now - since
            guard silence >= DisplayWatchdog.patience else { return .wait }
            question = .pending(since: since, complained: true)
            return .silent(silence)
        }
    }

    public mutating func answered(now: Double) -> Double? {
        defer { question = .none }
        if case let .pending(since, true) = question { return now - since }
        return nil
    }
}
