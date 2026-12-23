// Whether another frame may be drawn, and what became of those that were. From CLEANROOM_II.md,
// sections 4.5 and 4.6.
// Manual: none; Mac-side drawing, no hardware modelled.
import Foundation

public struct DrawingStages: Equatable, Sendable {
    public var draws: Int
    public var gateClosed: Int
    public var noDrawable: Int
    public var noPass: Int
    public var failed: Int
    public var committed: Int
    public var finished: Int
    public var errors: Int
    public var givenUp: Int
    public var lastError: String?
    public init(draws: Int = 0, gateClosed: Int = 0, noDrawable: Int = 0, noPass: Int = 0, failed: Int = 0,
                committed: Int = 0, finished: Int = 0, errors: Int = 0, givenUp: Int = 0, lastError: String? = nil) {
        self.draws = draws; self.gateClosed = gateClosed; self.noDrawable = noDrawable; self.noPass = noPass
        self.failed = failed; self.committed = committed; self.finished = finished; self.errors = errors
        self.givenUp = givenUp; self.lastError = lastError
    }
    public var description: String {
        let values = [draws, gateClosed, noDrawable, noPass, failed, committed, finished, errors, givenUp]
        let labels = ["draw called", "last frame still out", "no drawable", "no render pass", "setup failed", "committed", "finished", "finished with an error", "given up"]
        return zip(labels, values).map { "\($0) \($1)" }.joined(separator: " | ") + (lastError.map { " | last error: " + $0 } ?? "")
    }
}

public final class FrameGate: @unchecked Sendable {
    private let lock = NSLock()
    private var newest = 0
    private var abandoned = 0
    private var outstanding = 0
    private var committedAt = 0.0
    private var closedUntil = 0.0
    private var backoff = 1.0
    private var totals = DrawingStages()
    public init() {}
    public var stalledFrames: Int {
        lock.lock(); defer { lock.unlock() }
        return totals.givenUp
    }
    public func adding(to stages: DrawingStages) -> DrawingStages {
        lock.lock(); defer { lock.unlock() }
        var result = stages
        result.finished = totals.finished
        result.errors = totals.errors
        result.givenUp = totals.givenUp
        result.lastError = totals.lastError
        return result
    }
    public func isOpen(now: Double) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard now >= closedUntil else { return false }
        if outstanding == 0 { return true }
        guard now - committedAt >= 1 else { return false }
        totals.givenUp += outstanding
        outstanding = 0
        abandoned = newest
        return true
    }
    public func committed(now: Double) -> Int {
        lock.lock(); defer { lock.unlock() }
        newest += 1
        outstanding += 1
        committedAt = now
        return newest
    }
    public func completed(_ number: Int, error: String? = nil) {
        lock.lock(); defer { lock.unlock() }
        if number > abandoned { outstanding -= 1 }
        backoff = 1
        totals.finished += 1
        if let error { totals.errors += 1; totals.lastError = error }
    }
    public func starved(now: Double) {
        lock.lock(); defer { lock.unlock() }
        closedUntil = now + backoff
        backoff = min(32, backoff * 2)
    }
}
