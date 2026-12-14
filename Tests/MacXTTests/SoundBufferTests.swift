import EmulatorAudio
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
@testable import MacXTCore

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
