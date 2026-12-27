// Adapted from MacXTChips/Ethernet/Sources/MB8795Ethernet/FrameLine.swift.
// Copyright (c) 2026 AgentiLoop.ai, a Logos InkPen LLC company.
// MIT license: see THIRD_PARTY_NOTICES.md in MacXTPlus.
import os

/// Bounded FIFO between the packet-filter queue and the machine thread.
final class FrameLine: Sendable {
    static let capacity = 512
    private struct Line {
        var frames = [[UInt8]](repeating: [], count: FrameLine.capacity)
        var head = 0, count = 0
        var sent = 0, received = 0
    }
    private let line = OSAllocatedUnfairLock(initialState: Line())
    private struct Arrival { var call: (@Sendable () -> Void)? }
    private let arrival = OSAllocatedUnfairLock(initialState: Arrival())

    func whenFramesArrive(_ call: @escaping @Sendable () -> Void) { arrival.withLock { $0.call = call } }
    var counts: (sent: Int, received: Int) { line.withLock { ($0.sent, $0.received) } }
    func countSent() { line.withLock { $0.sent += 1 } }

    func append(_ frame: [UInt8]) {
        let isFirst = line.withLock { line in
            guard line.count < Self.capacity else { return false }
            line.frames[(line.head + line.count) % Self.capacity] = frame
            line.count += 1
            return line.count == 1
        }
        if isFirst { arrival.withLock { $0.call }?() }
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
