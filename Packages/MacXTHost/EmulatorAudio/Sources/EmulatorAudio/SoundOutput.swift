// Clean-room host sound output, written from CLEANROOM_SPEC.md only.

import AVFoundation

/// Fixed-capacity FIFO of interleaved stereo samples that drops its oldest samples on overflow.
/// Samples move in and out as at most two contiguous block copies, never one by one.
private struct SampleRing {
    private var storage: [Int16]
    private var head = 0
    private(set) var count = 0
    let capacity: Int

    init(capacity: Int) {
        storage = [Int16](repeating: 0, count: capacity)
        self.capacity = capacity
    }

    /// Folds an index below twice the capacity back into the storage, without a division.
    private func wrapped(_ index: Int) -> Int { index >= capacity ? index - capacity : index }

    /// The `n` oldest samples as the two runs of storage they lie in (the second may be empty).
    func withRuns<R>(first n: Int, _ body: (UnsafeBufferPointer<Int16>, UnsafeBufferPointer<Int16>) -> R) -> R {
        storage.withUnsafeBufferPointer { all in
            let firstLength = min(n, capacity - head)
            return body(UnsafeBufferPointer(rebasing: all[head ..< head + firstLength]),
                        UnsafeBufferPointer(rebasing: all[0 ..< n - firstLength]))
        }
    }

    mutating func drop(_ n: Int) {
        head = wrapped(head + n)
        count -= n
    }

    /// Returns how many samples were thrown away to make room: the oldest queued, and
    /// the start of an append larger than the ring.
    @discardableResult
    mutating func push(_ samples: [Int16]) -> Int {
        let kept = min(samples.count, capacity)
        guard kept > 0 else { return 0 }
        let overflow = max(0, count + kept - capacity)
        if overflow > 0 { drop(overflow) }
        let tail = wrapped(head + count)
        let firstLength = min(kept, capacity - tail)
        samples.withUnsafeBufferPointer { source in
            guard let from = source.baseAddress.map({ $0 + (samples.count - kept) }) else { return }
            storage.withUnsafeMutableBufferPointer { slots in
                guard let base = slots.baseAddress else { return }
                (base + tail).update(from: from, count: firstLength)
                base.update(from: from + firstLength, count: kept - firstLength)
            }
        }
        count += kept
        return overflow + samples.count - kept
    }

    mutating func pop(_ n: Int) -> [Int16] {
        let taken = withRuns(first: n) { first, second in
            [Int16](unsafeUninitializedCapacity: n) { out, made in
                guard let base = out.baseAddress else { return }
                first.baseAddress.map { base.initialize(from: $0, count: first.count) }
                second.baseAddress.map { (base + first.count).initialize(from: $0, count: second.count) }
                made = n
            }
        }
        drop(n)
        return taken
    }
}

public final class SoundBuffer: @unchecked Sendable {
    public static let rate = 44_100

    /// What has gone through the buffer since it was made, in frames.
    public struct Tally: Equatable, Sendable {
        /// Handed to the Mac's sound output.
        public var rendered = 0
        /// Silence played inside a sound because the guest's samples came late: a pause of
        /// at most `longestGap` between two stretches of sound.
        public var missing = 0
        /// Thrown away because the Mac did not take them before the buffer was full.
        public var dropped = 0

        public init(rendered: Int = 0, missing: Int = 0, dropped: Int = 0) {
            self.rendered = rendered
            self.missing = missing
            self.dropped = dropped
        }
    }

    /// A longer silence than this is the end of a sound, not a gap in one: a quarter second.
    public static let longestGap = rate / 4

    /// Samples queued before playback (re)starts: 50 ms of stereo.
    private static let lead = rate / 10
    /// 1 / 32768: a power of two, so multiplying by it gives exactly what dividing would.
    private static let unit: Float = 1.0 / 32768

    /// Turns interleaved samples, split over two runs, into float frames from `left[0]` on.
    /// Without `right`, each frame is the mean of its two channels. A frame may straddle the runs.
    private static func convert(_ first: UnsafeBufferPointer<Int16>, _ second: UnsafeBufferPointer<Int16>,
                                left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?) {
        func frames(_ s: UnsafePointer<Int16>, _ count: Int, at start: Int) {
            if let right {
                for i in 0..<count {
                    left[start + i] = Float(s[2 * i]) * unit
                    right[start + i] = Float(s[2 * i + 1]) * unit
                }
            } else {
                for i in 0..<count {
                    left[start + i] = (Float(s[2 * i]) * unit + Float(s[2 * i + 1]) * unit) / 2
                }
            }
        }
        var frame = 0
        if let a = first.baseAddress {
            frames(a, first.count / 2, at: 0)
            frame = first.count / 2
        }
        guard let b = second.baseAddress else { return }
        var skip = 0
        if first.count & 1 == 1, let a = first.baseAddress {
            let l = Float(a[first.count - 1]) * unit, r = Float(b[0]) * unit
            if let right {
                left[frame] = l
                right[frame] = r
            } else {
                left[frame] = (l + r) / 2
            }
            frame += 1
            skip = 1
        }
        frames(b + skip, (second.count - skip) / 2, at: frame)
    }

    private let lock = NSLock()
    private var ring = SampleRing(capacity: rate * 2)
    private var playing = false
    private var freshSamples = false
    private var muted = false
    private var counted = Tally()
    /// Frames of silence since playback ran dry, while it may yet turn out to be a gap.
    private var gap: Int?

    public init() {}

    public var isMuted: Bool {
        get { lock.withLock { muted } }
        set { lock.withLock { muted = newValue } }
    }

    public var pendingFrames: Int { lock.withLock { ring.count / 2 } }

    public var tally: Tally { lock.withLock { counted } }

    public func append(_ samples: [Int16]) {
        lock.withLock {
            counted.dropped += ring.push(samples) / 2
            freshSamples = true
        }
    }

    public func take(frames: Int) -> [Int16] {
        lock.withLock { ring.pop(min(2 * frames, ring.count)) }
    }

    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        lock.withLock {
            // Start once the lead is queued, or once the guest has stopped adding to a short sound.
            if !playing && (ring.count >= Self.lead || (ring.count > 0 && !freshSamples)) {
                playing = true
                // The sound went on after a short silence: those frames were missing from it.
                counted.missing += gap ?? 0
                gap = nil
            }
            freshSamples = false

            let available = playing ? min(frames, ring.count / 2) : 0
            let audible = muted ? 0 : available
            if audible > 0 {
                ring.withRuns(first: 2 * audible) { first, second in
                    Self.convert(first, second, left: left, right: right)
                }
            }
            let silent = frames - audible
            if silent > 0 {
                (left + audible).update(repeating: 0, count: silent)
                right.map { ($0 + audible).update(repeating: 0, count: silent) }
            }
            ring.drop(2 * available)
            counted.rendered += available
            if available < frames {
                let silence = frames - available
                if playing {
                    gap = silence
                } else if let sofar = gap {
                    gap = sofar + silence > Self.longestGap ? nil : sofar + silence
                }
                playing = false
            }
        }
    }
}

@MainActor
public final class SoundPlayer {
    public let buffer: SoundBuffer
    public private(set) var failure: String?

    /// Seconds of silence after which the engine is paused.
    private static let idleLimit: TimeInterval = 3

    private let engine = AVAudioEngine()
    private var quietSince: TimeInterval?

    public init(buffer: SoundBuffer) {
        self.buffer = buffer
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(SoundBuffer.rate), channels: 2) else {
            failure = "Could not create the stereo audio format."
            return
        }
        let source = Self.makeSource(format: format, buffer: buffer)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
    }

    /// Built outside the main actor: the render block runs on the audio thread.
    private nonisolated static func makeSource(format: AVAudioFormat, buffer: SoundBuffer) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, list -> OSStatus in
            let channels = UnsafeMutableAudioBufferListPointer(list)
            guard let first = channels.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let second = channels.count > 1 ? channels[1].mData?.assumingMemoryBound(to: Float.self) : nil
            buffer.render(left: first, right: second, frames: Int(frameCount))
            return noErr
        }
    }

    public var isRunning: Bool { engine.isRunning }

    public func service(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if buffer.pendingFrames > 0 {
            quietSince = nil
            guard !engine.isRunning, failure == nil else { return }
            do { try engine.start() } catch { failure = error.localizedDescription }
        } else if engine.isRunning {
            let since = quietSince ?? now
            quietSince = since
            if now - since > Self.idleLimit {
                engine.pause()
                quietSince = nil
            }
        }
    }

    public func stop() {
        engine.stop()
        _ = buffer.take(frames: Int.max / 4)
    }
}
