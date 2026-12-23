import Foundation
import os
import Testing
@testable import EmulatorAudio

/// An engine that notes what it is told, can be slow, and fails as often as it is asked to.
private final class Engine: PlaybackEngine, @unchecked Sendable {
    struct State {
        var log: [String] = []
        var isRunning = false
        var failures = 0
        var delay = 0.0
    }
    let state = OSAllocatedUnfairLock(initialState: State())
    var log: [String] { state.withLock { $0.log } }
    var isRunning: Bool { state.withLock { $0.isRunning } }

    private func note(_ what: String, running: Bool) {
        Thread.sleep(forTimeInterval: state.withLock { $0.delay })
        state.withLock { $0.log.append(what); $0.isRunning = running }
    }
    func start() throws {
        let fails = state.withLock { state in
            defer { state.failures = max(0, state.failures - 1) }
            return state.failures > 0
        }
        note(fails ? "failed" : "start", running: !fails)
        if fails { throw SoundPlayer.Failure("no output") }
    }
    func pause() { note("pause", running: false) }
    func stop() { note("stop", running: false) }
}

private let sound = [Int16](repeating: 0, count: 100)

@MainActor @Test func theMainThreadNeverWaitsForTheEngine() {
    let engine = Engine(), buffer = SoundBuffer()
    engine.state.withLock { $0.delay = 0.3 }
    let began = ProcessInfo.processInfo.systemUptime
    let player = SoundPlayer(buffer: buffer) { Thread.sleep(forTimeInterval: 0.3); return engine }
    buffer.append(sound)
    player.service(now: 0)
    #expect(player.isRunning)
    _ = buffer.take(frames: 50)
    player.service(now: 1)
    player.service(now: 4.5)
    #expect(!player.isRunning)
    buffer.append(sound)
    player.service(now: 5)
    player.stop()
    #expect(ProcessInfo.processInfo.systemUptime - began < 0.25)
    #expect(!player.isRunning && buffer.pendingFrames == 0)
    // All of it was done, in order.
    player.settle()
    #expect(engine.log == ["start", "pause", "start", "stop"] && !engine.isRunning)
}

@MainActor @Test func anEngineThatStopsByItselfIsStartedAgain() {
    let engine = Engine(), buffer = SoundBuffer()
    let player = SoundPlayer(buffer: buffer) { engine }
    buffer.append(sound)
    for now in stride(from: 0, to: 2, by: 1.0 / 120) { player.service(now: now) }
    player.settle()
    #expect(engine.log == ["start"])
    engine.state.withLock { $0.isRunning = false }      // the headphones were unplugged
    player.service(now: 2.3)
    player.settle()
    #expect(engine.log == ["start", "start"] && engine.isRunning)
}

@MainActor @Test func anEngineThatWouldNotStartIsTriedAgain() {
    let engine = Engine(), buffer = SoundBuffer()
    engine.state.withLock { $0.failures = 3 }
    let player = SoundPlayer(buffer: buffer) { engine }
    buffer.append(sound)
    player.service(now: 0)
    player.settle()
    #expect(player.failure == "no output" && !player.isRunning)
    // Not at every display refresh.
    for tick in 1...240 { player.service(now: Double(tick) / 120); player.settle() }
    #expect(engine.log == ["failed", "failed"])
    player.service(now: 6)
    player.settle()
    #expect(player.failure != nil)
    player.service(now: 12)
    player.settle()
    #expect(player.failure == nil && player.isRunning && engine.log == ["failed", "failed", "failed", "start"])
}

@MainActor @Test func anEngineThatCannotBeMadeIsAFailureAndMadeLater() {
    let engine = Engine(), buffer = SoundBuffer(), broken = OSAllocatedUnfairLock(initialState: true)
    let player = SoundPlayer(buffer: buffer) {
        if broken.withLock({ $0 }) { throw SoundPlayer.Failure("no format") }
        return engine
    }
    player.settle()
    #expect(player.failure == "no format")
    broken.withLock { $0 = false }
    buffer.append(sound)
    player.service(now: 0)
    player.settle()
    #expect(player.failure == nil && engine.isRunning)
}

/// One thread appends and another plays, as the emulation and the Mac do: every frame comes
/// once and in order.
@Test func framesArriveOnceAndInOrderBetweenTwoThreads() async {
    let buffer = SoundBuffer(), total = 400_000
    let writer = Task.detached {
        var next = 0
        while next < total {
            guard buffer.pendingFrames < 20_000 else { await Task.yield(); continue }
            let size = min(total - next, 1 + next % 1500)
            buffer.append((next..<next + size).flatMap { [Int16(truncatingIfNeeded: $0), Int16(truncatingIfNeeded: ~$0)] })
            next += size
        }
    }
    var left = [Float](repeating: 0, count: 512), right = left, next = 0, wrong = 0
    let deadline = Date().addingTimeInterval(60)
    while next < total, Date() < deadline {
        let before = buffer.tally.rendered
        buffer.render(left: &left, right: &right, frames: 512)
        for frame in 0..<buffer.tally.rendered - before {
            if left[frame] * 32768 != Float(Int16(truncatingIfNeeded: next)) || right[frame] * 32768 != Float(Int16(truncatingIfNeeded: ~next)) { wrong += 1 }
            next += 1
        }
    }
    await writer.value
    #expect(next == total && wrong == 0 && buffer.tally.dropped == 0)
}
