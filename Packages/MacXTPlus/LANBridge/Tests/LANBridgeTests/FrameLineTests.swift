import Testing
import os
@testable import LANBridge

@Test func frameQueuePreservesBoundAndFIFO() {
    let line = FrameLine()
    let arrivals = OSAllocatedUnfairLock(initialState: 0)
    line.whenFramesArrive { arrivals.withLock { $0 += 1 } }
    for index in 0..<FrameLine.capacity { line.append([UInt8(truncatingIfNeeded: index)]) }
    line.append([99])
    #expect(arrivals.withLock { $0 } == 1)
    for index in 0..<FrameLine.capacity { #expect(line.take() == [UInt8(truncatingIfNeeded: index)]) }
    #expect(line.take() == nil)
    line.append([42])
    #expect(arrivals.withLock { $0 } == 2)
    #expect(line.take() == [42])
    line.countSent()
    #expect(line.counts.sent == 1)
    #expect(line.counts.received == FrameLine.capacity + 1)
}
