import AVFoundation

/// Sound the guest has played and the host has not yet: 16-bit stereo frames at 44.1 kHz,
/// left sample first. The emulation thread appends, the host's audio thread reads.
final class SoundBuffer: @unchecked Sendable {
    static let rate = 44_100
    // One second. More than that waiting means the host is not playing; the oldest goes.
    private static let capacity = rate * 2
    // Playing starts once this much is waiting (50 ms), or the guest has stopped adding.
    private static let lead = rate / 20 * 2

    private let lock = NSLock()
    private var ring = [Int16](repeating: 0, count: capacity)
    private var head = 0
    private var count = 0
    private var playing = false
    private var appendedSinceRead = false
    /// When set, what is read plays as silence.
    var isMuted: Bool {
        get { lock.withLock { muted } }
        set { lock.withLock { muted = newValue } }
    }
    private var muted = false

    /// Frames waiting to be played.
    var pendingFrames: Int { lock.withLock { count / 2 } }

    /// Adds interleaved samples, an even number of them.
    func append(_ samples: [Int16]) {
        lock.withLock {
            for sample in samples {
                if count == Self.capacity {
                    head = (head + 1) % Self.capacity
                    count -= 1
                }
                ring[(head + count) % Self.capacity] = sample
                count += 1
            }
            appendedSinceRead = true
        }
    }

    /// Takes up to `frames` frames, oldest first, as interleaved samples.
    func take(frames: Int) -> [Int16] {
        lock.withLock {
            let samples = min(frames * 2, count)
            let taken = (0..<samples).map { ring[(head + $0) % Self.capacity] }
            head = (head + samples) % Self.capacity
            count -= samples
            return taken
        }
    }

    /// Fills the host's two channels with the next `frames` frames, silence where the
    /// guest has provided none. A sound starts after a short lead, so that it then plays
    /// without gaps while the guest keeps up.
    func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        lock.lock()
        defer { lock.unlock() }
        if !playing && (count >= Self.lead || (count > 0 && !appendedSinceRead)) { playing = true }
        appendedSinceRead = false
        for frame in 0..<frames {
            var l: Float = 0, r: Float = 0
            if playing && count >= 2 {
                l = Float(ring[head]) / 32768
                r = Float(ring[(head + 1) % Self.capacity]) / 32768
                head = (head + 2) % Self.capacity
                count -= 2
            } else {
                playing = false
            }
            if muted { l = 0; r = 0 }
            left[frame] = l
            if let right { right[frame] = r } else { left[frame] = (l + r) / 2 }
        }
    }
}

/// Plays a `SoundBuffer` on the host's default output. The audio engine runs only while
/// there is something to play: `service` starts it and stops it again after a few
/// seconds of silence.
@MainActor
final class SoundPlayer {
    let buffer: SoundBuffer
    private let engine = AVAudioEngine()
    private var quietSince: TimeInterval?
    private(set) var failure: String?

    init(buffer: SoundBuffer) {
        self.buffer = buffer
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(SoundBuffer.rate), channels: 2)!
        let source = Self.source(of: buffer, format: format)
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
    }

    // The render block runs on the audio thread, so it is made outside the main actor.
    private nonisolated static func source(of buffer: SoundBuffer, format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { _, _, frameCount, audioBufferList -> OSStatus in
            let list = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let left = list.first?.mData?.assumingMemoryBound(to: Float.self) else { return noErr }
            let right = list.count > 1 ? list[1].mData?.assumingMemoryBound(to: Float.self) : nil
            buffer.render(left: left, right: right, frames: Int(frameCount))
            return noErr
        }
    }

    var isRunning: Bool { engine.isRunning }

    /// Call regularly, at the display's refresh or so.
    func service(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if buffer.pendingFrames > 0 {
            quietSince = nil
            guard !engine.isRunning, failure == nil else { return }
            do { try engine.start() } catch { failure = "\(error)" }
        } else if engine.isRunning {
            if let since = quietSince {
                if now - since > 3 { engine.pause(); quietSince = nil }
            } else {
                quietSince = now
            }
        }
    }

    func stop() {
        engine.stop()
        _ = buffer.take(frames: .max / 4)
    }
}
