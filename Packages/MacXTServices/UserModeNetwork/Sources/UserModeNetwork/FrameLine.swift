// The frames waiting for the guest. From CLEANROOM_II.md, section 4.1.
// Manual: none; MacXT's own.
import os

/// Frames for the guest in the order they were made, at most 512 of them: what comes when it
/// is full is lost, as on a wire nobody listens to. Filled on the network's queue and emptied by
/// the machine's thread, which asks far more often than there is anything.
final class FrameLine: Sendable {
    static let capacity = 512

    private struct Line {
        /// A ring: `count` frames from `head` on.
        var frames = [[UInt8]](repeating: [], count: FrameLine.capacity)
        var head = 0, count = 0
        var sent = 0, received = 0
    }
    private let line = OSAllocatedUnfairLock(initialState: Line())

    var counts: (sent: Int, received: Int) { line.withLock { ($0.sent, $0.received) } }

    func countSent() { line.withLock { $0.sent += 1 } }

    func append(_ frame: [UInt8]) {
        line.withLock { line in
            guard line.count < Self.capacity else { return }
            line.frames[(line.head + line.count) % Self.capacity] = frame
            line.count += 1
        }
    }

    func take() -> [UInt8]? {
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
