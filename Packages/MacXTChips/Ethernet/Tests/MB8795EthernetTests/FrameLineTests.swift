import MB8795Ethernet
import os
import Testing

@Test func onlyAFrameThatFindsTheLineEmptyIsAnnounced() {
    let line = FrameLine(), calls = OSAllocatedUnfairLock(initialState: 0)
    line.append([0])
    line.whenFramesArrive { calls.withLock { $0 += 1 } }
    line.append([1])
    #expect(calls.withLock { $0 } == 0)
    while line.take() != nil {}
    line.append([2])
    line.append([3])
    #expect(calls.withLock { $0 } == 1)
    #expect(line.take() == [2] && line.take() == [3])
    // Whoever is called may take the frame there and then.
    line.whenFramesArrive { [unowned line] in _ = line.take() }
    line.append([4])
    #expect(line.take() == nil)
}

/// A closure kept bare in a lock is wrapped once more each time the lock is taken, until calling it
/// takes more stack than there is.
@Test func theCallStaysTheSameHoweverManyFramesCame() {
    let line = FrameLine(), calls = OSAllocatedUnfairLock(initialState: 0)
    line.whenFramesArrive { calls.withLock { $0 += 1 } }
    for _ in 0..<200_000 {
        line.append([1])
        _ = line.take()
    }
    #expect(calls.withLock { $0 } == 200_000)
}
