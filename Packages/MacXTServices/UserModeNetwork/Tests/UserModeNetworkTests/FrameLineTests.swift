import os
import Testing
@testable import UserModeNetwork

@Test func frameLinePreservesCapacityOrderCountsAndWakeups() {
    let line = FrameLine()
    let arrivals = OSAllocatedUnfairLock(initialState: 0)
    line.whenFramesArrive {
        // Reentrant access must not be called while the frame lock is held.
        _ = line.counts
        arrivals.withLock { $0 += 1 }
    }
    #expect(line.take() == nil)
    line.countSent()
    for i in 0..<FrameLine.capacity {
        line.append([UInt8(truncatingIfNeeded: i)])
    }
    line.append([99])
    #expect(arrivals.withLock { $0 } == 1)
    for i in 0..<256 {
        #expect(line.take() == [UInt8(truncatingIfNeeded: i)])
    }
    for _ in 0..<256 { line.append([42]) }
    for i in 256..<FrameLine.capacity {
        #expect(line.take() == [UInt8(truncatingIfNeeded: i)])
    }
    for _ in 0..<256 { #expect(line.take() == [42]) }
    #expect(line.take() == nil)
    #expect(line.counts.sent == 1)
    #expect(line.counts.received == 768)
    line.append([7])
    #expect(arrivals.withLock { $0 } == 2)
    let retained = line.take()
    line.append([8])
    #expect(retained == [7])
    #expect(line.take() == [8])
    #expect(arrivals.withLock { $0 } == 3)
}