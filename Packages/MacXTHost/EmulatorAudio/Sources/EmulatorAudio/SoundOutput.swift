// Clean-room host sound output, written from CLEANROOM_SPEC.md only.

import AVFoundation

/// Fixed-capacity FIFO of interleaved stereo samples that drops its oldest samples on overflow.
private struct SampleRing {
    private var storage: [Int16]
    private var head = 0
    private(set) var count = 0

    init(capacity: Int) { storage = [Int16](repeating: 0, count: capacity) }

    var capacity: Int { storage.count }

    /// Physical slot of the i-th oldest sample.
    private func slot(_ i: Int) -> Int { (head + i) % capacity }

    subscript(i: Int) -> Int16 { storage[slot(i)] }

    mutating func drop(_ n: Int) {
        head = slot(n)
        count -= n
    }

    mutating func push<C: Collection>(_ samples: C) where C.Element == Int16 {
        let incoming = samples.suffix(capacity)
        let overflow = count + incoming.count - capacity
        if overflow > 0 { drop(overflow) }
        var tail = slot(count)
        for sample in incoming {
            storage[tail] = sample
            tail = tail + 1 == capacity ? 0 : tail + 1
        }
        count += incoming.count
    }

    mutating func pop(_ n: Int) -> [Int16] {
        let taken = (0..<n).map { self[$0] }
        drop(n)
        return taken
    }
}

public final class SoundBuffer: @unchecked Sendable {
    public static let rate = 44_100

    /// Samples queued before playback (re)starts: 50 ms of stereo.
    private static let lead = rate / 10
    private static let scale: Float = 32768

    private let lock = NSLock()
    private var ring = SampleRing(capacity: rate * 2)
    private var playing = false
    private var freshSamples = false
    private var muted = false

    public init() {}

    public var isMuted: Bool {
        get { lock.withLock { muted } }
        set { lock.withLock { muted = newValue } }
    }

    public var pendingFrames: Int { lock.withLock { ring.count / 2 } }

    public func append(_ samples: [Int16]) {
        lock.withLock {
            ring.push(samples)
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
            }
            freshSamples = false

            let available = playing ? min(frames, ring.count / 2) : 0
            let audible = muted ? 0 : available
            for frame in 0..<audible {
                let l = Float(ring[2 * frame]) / Self.scale
                let r = Float(ring[2 * frame + 1]) / Self.scale
                if let right {
                    left[frame] = l
                    right[frame] = r
                } else {
                    left[frame] = (l + r) / 2
                }
            }
            let silent = frames - audible
            if silent > 0 {
                (left + audible).update(repeating: 0, count: silent)
                right.map { ($0 + audible).update(repeating: 0, count: silent) }
            }
            ring.drop(2 * available)
            if available < frames { playing = false }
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
