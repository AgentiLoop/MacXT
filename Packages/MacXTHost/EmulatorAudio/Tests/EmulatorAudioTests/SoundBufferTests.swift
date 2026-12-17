import Foundation

@Test func soundRenderMatchesSamplewiseReference() {
    let buffer = SoundBuffer()
    let capacity = SoundBuffer.rate * 2
    var queue: [Int16] = []
    var playing = false, appended = false
    var seed: UInt64 = 73
    for step in 0..<400 {
        seed = seed &* 6364136223846793005 &+ 1
        if step % 3 != 0 {
            let count = step % 29 == 0 ? capacity + 6 : Int(seed % 6000) * 2
            let samples = (0..<count).map { Int16(truncatingIfNeeded: $0 &* 137 &+ step) }
            buffer.append(samples)
            queue.append(contentsOf: samples)
            if queue.count > capacity { queue.removeFirst(queue.count - capacity) }
            appended = true
        }
        let frames = step % 13 == 0 ? 0 : Int((seed >> 32) % 7000)
        let muted = step % 5 == 0, mono = step % 2 == 0
        buffer.isMuted = muted
        var left = [Float](repeating: 7, count: max(1, frames))
        var right = left
        var expectedLeft = left, expectedRight = right
        if !playing && (queue.count >= SoundBuffer.rate / 20 * 2 || (!queue.isEmpty && !appended)) { playing = true }
        appended = false
        var consumed = 0
        for frame in 0..<frames {
            var l: Float = 0, r: Float = 0
            if playing && queue.count - consumed >= 2 {
                l = Float(queue[consumed]) / 32768
                r = Float(queue[consumed + 1]) / 32768
                consumed += 2
            } else { playing = false }
            if muted { l = 0; r = 0 }
            expectedLeft[frame] = mono ? (l + r) / 2 : l
            if !mono { expectedRight[frame] = r }
        }
        queue.removeFirst(consumed)
        if mono { buffer.render(left: &left, right: nil, frames: frames) }
        else { buffer.render(left: &left, right: &right, frames: frames) }
        #expect(left == expectedLeft)
        #expect(right == expectedRight)
        #expect(buffer.pendingFrames == queue.count / 2)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SOUND_RENDER_BENCHMARK"] == "1"))
func soundRenderBenchmark() {
    let samples = (0..<1024).map { Int16(truncatingIfNeeded: $0 * 137) }
    for mode in 0..<3 {
        let buffer = SoundBuffer()
        buffer.append([Int16](repeating: 0, count: SoundBuffer.rate / 10))
        buffer.isMuted = mode == 2
        var left = [Float](repeating: 0, count: 512), right = left
        var checksum: Float = 0
        let start = ProcessInfo.processInfo.systemUptime
        for _ in 0..<20_000 {
            buffer.append(samples)
            if mode == 1 { buffer.render(left: &left, right: nil, frames: 512) }
            else { buffer.render(left: &left, right: &right, frames: 512) }
            checksum += left[511]
        }
        print(String(format: "SOUND RENDER mode %d: %.6f s checksum %.6f", mode,
                     ProcessInfo.processInfo.systemUptime - start, checksum))
        #expect(buffer.pendingFrames == SoundBuffer.rate / 20)
    }
}
import Testing
import EmulatorAudio

@Test func soundBufferBulkCopiesMatchSampleQueue() {
    let buffer = SoundBuffer()
    let capacity = SoundBuffer.rate * 2
    var expected: [Int16] = []
    var seed: UInt64 = 42
    for step in 0..<300 {
        seed = seed &* 6364136223846793005 &+ 1
        let size = step % 17 == 0 ? capacity * 3 + 18 : Int(seed % 8192) * 2
        let samples = (0..<size).map { Int16(truncatingIfNeeded: $0 + step * 37) }
        buffer.append(samples)
        expected.append(contentsOf: samples)
        if expected.count > capacity { expected.removeFirst(expected.count - capacity) }
        let frames = step % 11 == 0 ? capacity : Int((seed >> 32) % 4096)
        let count = min(frames * 2, expected.count)
        #expect(buffer.take(frames: frames) == Array(expected.prefix(count)))
        expected.removeFirst(count)
        #expect(buffer.pendingFrames == expected.count / 2)
    }
    buffer.append([])
    #expect(buffer.take(frames: 0).isEmpty)
    #expect(buffer.take(frames: .max / 4) == expected)
    #expect(buffer.take(frames: 1).isEmpty)
}

@Test func soundBufferBulkCopiesRenderAcrossWrap() {
    let buffer = SoundBuffer()
    let capacity = SoundBuffer.rate * 2
    buffer.append([Int16](repeating: 0, count: capacity - 4))
    _ = buffer.take(frames: (capacity - 4) / 2)
    buffer.append([16384, -16384, 8192, -8192, 4096, -4096])
    var left = [Float](repeating: 1, count: 4)
    var right = left
    buffer.render(left: &left, right: &right, frames: 4)
    #expect(left == [0, 0, 0, 0])
    buffer.render(left: &left, right: &right, frames: 4)
    #expect(left == [0.5, 0.25, 0.125, 0])
    #expect(right == [-0.5, -0.25, -0.125, 0])
    #expect(buffer.pendingFrames == 0)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MACXT_SOUND_BENCHMARK"] == "1"))
func soundBufferBulkCopyBenchmark() {
    let buffer = SoundBuffer()
    let samples = (0..<1024).map { Int16($0) }
    let oversized = [Int16](repeating: 123, count: SoundBuffer.rate * 8)
    var checksum: Int64 = 0
    let start = ProcessInfo.processInfo.systemUptime
    for _ in 0..<20_000 {
        buffer.append(samples)
        let result = buffer.take(frames: 512)
        checksum += Int64(result.last ?? 0)
    }
    let batches = ProcessInfo.processInfo.systemUptime - start
    let overflowStart = ProcessInfo.processInfo.systemUptime
    for _ in 0..<200 { buffer.append(oversized) }
    let overflow = ProcessInfo.processInfo.systemUptime - overflowStart
    #expect(checksum == 20_460_000)
    #expect(buffer.pendingFrames == SoundBuffer.rate)
    #expect(buffer.take(frames: SoundBuffer.rate).allSatisfy { $0 == 123 })
    print(String(format: "SOUND BENCH batches %.6f s, overflow %.6f s", batches, overflow))
}

/// Renders `frames` frames and discards them.
private func play(_ buffer: SoundBuffer, _ frames: Int) {
    var left = [Float](repeating: 0, count: max(1, frames)), right = left
    buffer.render(left: &left, right: &right, frames: frames)
}

@Test func soundTallyCountsFramesTheMacDidNotTake() {
    let buffer = SoundBuffer()
    let capacity = SoundBuffer.rate           // frames the buffer holds
    #expect(buffer.tally == SoundBuffer.Tally())
    // Filling it loses nothing; every frame after that pushes the oldest one out.
    buffer.append([Int16](repeating: 1, count: capacity * 2))
    #expect(buffer.tally.dropped == 0)
    buffer.append([Int16](repeating: 2, count: 200))
    #expect(buffer.tally.dropped == 100)
    // An append larger than the buffer loses what was queued and its own beginning.
    buffer.append([Int16](repeating: 3, count: capacity * 2 + 60))
    #expect(buffer.tally.dropped == 100 + capacity + 30)
    #expect(buffer.pendingFrames == capacity && buffer.tally.rendered == 0 && buffer.tally.missing == 0)
    // Taking samples out by hand is neither rendering nor dropping.
    _ = buffer.take(frames: 10)
    #expect(buffer.tally == SoundBuffer.Tally(rendered: 0, missing: 0, dropped: 100 + capacity + 30))
}

@Test func soundTallyCountsSilenceInsideASoundButNotAfterIt() {
    let lead = SoundBuffer.rate / 20          // frames queued before playback starts
    let buffer = SoundBuffer()
    buffer.isMuted = true                     // muted frames are taken, so they count as rendered
    buffer.append([Int16](repeating: 5, count: lead * 2))
    play(buffer, 1000)
    #expect(buffer.tally == SoundBuffer.Tally(rendered: 1000, missing: 0, dropped: 0))
    // The guest falls behind: 205 frames are left and 500 are asked for.
    play(buffer, lead - 1000 + 295)
    #expect(buffer.tally == SoundBuffer.Tally(rendered: lead, missing: 0, dropped: 0))
    // Still nothing to play for two more calls, then the sound goes on: all of that silence was missing.
    play(buffer, 400)
    play(buffer, 0)
    buffer.append([Int16](repeating: 6, count: lead * 2))
    play(buffer, 300)
    #expect(buffer.tally == SoundBuffer.Tally(rendered: lead + 300, missing: 295 + 400, dropped: 0))

    // The sound ends: the buffer runs dry and stays dry for longer than a gap can be.
    play(buffer, lead)
    #expect(buffer.tally.rendered == 2 * lead && buffer.tally.missing == 695)
    play(buffer, SoundBuffer.longestGap)
    // A new sound after that is a new sound; the silence before it is not counted.
    buffer.append([Int16](repeating: 7, count: lead * 2))
    play(buffer, 100)
    #expect(buffer.tally == SoundBuffer.Tally(rendered: 2 * lead + 100, missing: 695, dropped: 0))

    // A silence of exactly the longest gap still counts; one frame more does not.
    for extra in [0, 1] {
        let other = SoundBuffer()
        other.append([Int16](repeating: 1, count: lead * 2))
        play(other, lead + 25)                               // 25 frames short
        play(other, SoundBuffer.longestGap - 25 + extra)
        other.append([Int16](repeating: 1, count: lead * 2))
        play(other, 10)
        #expect(other.tally.missing == (extra == 0 ? SoundBuffer.longestGap : 0))
    }
}


@Test func soundGapAccountingIsIndependentOfRenderPartition() {
    let lead = SoundBuffer.rate / 20
    for silence in [0, 1, SoundBuffer.longestGap - 1, SoundBuffer.longestGap,
                    SoundBuffer.longestGap + 1, SoundBuffer.longestGap * 2] {
        for first in Set([0, min(1, silence), silence / 2, silence]) {
            let buffer = SoundBuffer()
            buffer.append([Int16](repeating: 4096, count: lead * 2))
            play(buffer, lead + first)
            if first < silence { play(buffer, silence - first) }
            buffer.append([Int16](repeating: 8192, count: lead * 2))
            var left: Float = -1, right: Float = -1
            buffer.render(left: &left, right: &right, frames: 1)
            #expect(left == 0.25 && right == 0.25)
            #expect(buffer.pendingFrames == lead - 1)
            #expect(buffer.tally == SoundBuffer.Tally(
                rendered: lead + 1,
                missing: silence <= SoundBuffer.longestGap ? silence : 0,
                dropped: 0))
        }
    }
}


@Test func soundRenderJoinsAFrameSplitAtTheRingsEnd() {
    let capacity = SoundBuffer.rate * 2
    for mono in [false, true] {
        let buffer = SoundBuffer()
        // Taking all of an odd number of samples leaves the head on an odd slot, three
        // before the ring's end, so the second frame below has one half on either side.
        buffer.append([Int16](repeating: 0, count: capacity - 3))
        _ = buffer.take(frames: capacity)
        buffer.append([16384, 8192, -16384, 4096, 8192, 0, -8192, 16384])
        var left = [Float](repeating: 9, count: 4), right = left
        for _ in 0..<2 {   // the first call only notices the guest has stopped adding samples
            if mono { buffer.render(left: &left, right: nil, frames: 4) }
            else { buffer.render(left: &left, right: &right, frames: 4) }
        }
        if mono {
            #expect(left == [0.375, -0.1875, 0.125, 0.125])
        } else {
            #expect(left == [0.5, -0.5, 0.25, -0.25])
            #expect(right == [0.25, 0.125, 0, 0.5])
        }
        #expect(buffer.pendingFrames == 0)
    }
}
