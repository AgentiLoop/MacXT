// The frames waiting for the guest, for whatever is at the other end of its wire (a
// `NetworkAttachment`): the built-in network and the bridge.
// Manual: none; MacXT's own.
import os

/// Frames for the guest in the order they were made, at most 512 of them: what comes when it
/// is full is lost, as on a wire nobody listens to. Filled on the attachment's queue and emptied by
/// the machine's thread, which asks far more often than there is anything.
public final class FrameLine: Sendable {
    public static let capacity = 512

    private struct Line {
        /// A ring: `count` frames from `head` on.
        var frames = [[UInt8]](repeating: [], count: FrameLine.capacity)
        var head = 0, count = 0
        var sent = 0, received = 0
    }
    private let line = OSAllocatedUnfairLock(initialState: Line())
    /// In a structure: a bare closure would be wrapped once more each time the lock is taken.
    private struct Arrival { var call: (@Sendable () -> Void)? }
    private let arrival = OSAllocatedUnfairLock(initialState: Arrival())

    /// Called after each frame that finds the line empty.
    public func whenFramesArrive(_ call: @escaping @Sendable () -> Void) { arrival.withLock { $0.call = call } }

    public init() {}

    /// Frames the guest sent, and frames it took.
    public var counts: (sent: Int, received: Int) { line.withLock { ($0.sent, $0.received) } }

    public func countSent() { line.withLock { $0.sent += 1 } }

    public func append(_ frame: [UInt8]) {
        let isFirst = line.withLock { line in
            guard line.count < Self.capacity else { return false }
            line.frames[(line.head + line.count) % Self.capacity] = frame
            line.count += 1
            return line.count == 1
        }
        if isFirst { arrival.withLock { $0.call }?() }
    }

    public func take() -> [UInt8]? {
        line.withLock { line in
            guard line.count > 0 else { return nil }
            var frame: [UInt8] = []
            swap(&frame, &line.frames[line.head])
            line.head = (line.head + 1) % Self.capacity
            line.count -= 1
            line.received += 1
            return frame
        }
    }
}
