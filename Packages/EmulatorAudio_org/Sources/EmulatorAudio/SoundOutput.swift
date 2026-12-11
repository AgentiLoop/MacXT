// Legacy extraction from MacXT; see NOTICE.md and PROVENANCE.json.
import AVFoundation

/// Sound the guest has played and the host has not yet: 16-bit stereo frames at 44.1 kHz,
/// left sample first. The emulation thread appends, the host's audio thread reads.
public final class SoundBuffer: @unchecked Sendable {
    public init() {}

    public static let rate = 44_100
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
    public var isMuted: Bool {
        get { lock.withLock { muted } }
        set { lock.withLock { muted = newValue } }
    }
    private var muted = false

    /// Frames waiting to be played.
    public var pendingFrames: Int { lock.withLock { count / 2 } }

    /// Adds interleaved samples, an even number of them.
    public func append(_ samples: [Int16]) {
        lock.withLock {
            let retained = min(samples.count, Self.capacity)
            let discarded = max(0, count + retained - Self.capacity)
            head = (head + discarded) % Self.capacity
            count -= discarded
            let tail = (head + count) % Self.capacity
            let first = min(retained, Self.capacity - tail)
            let start = samples.count - retained
            ring.replaceSubrange(tail..<tail + first, with: samples[start..<start + first])
            ring.replaceSubrange(0..<retained - first, with: samples[start + first..<samples.count])
            count += retained
            appendedSinceRead = true
        }
    }

    /// Takes up to `frames` frames, oldest first, as interleaved samples.
    public func take(frames: Int) -> [Int16] {
        lock.withLock {
            let samples = min(frames * 2, count)
            let first = min(samples, Self.capacity - head)
            var taken = [Int16]()
            taken.reserveCapacity(samples)
            taken.append(contentsOf: ring[head..<head + first])
            taken.append(contentsOf: ring[0..<samples - first])
            head = (head + samples) % Self.capacity
            count -= samples
            return taken
        }
    }

    /// Fills the host's two channels with the next `frames` frames, silence where the
    /// guest has provided none. A sound starts after a short lead, so that it then plays
    /// without gaps while the guest keeps up.
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        lock.lock()
        defer { lock.unlock() }
        if !playing && (count >= Self.lead || (count > 0 && !appendedSinceRead)) { playing = true }
        appendedSinceRead = false
        let available = playing ? min(frames, count / 2) : 0
        let audible = muted ? 0 : available
        var frame = 0
        var source = head
        while frame < audible {
            let end = frame + min(audible - frame, (Self.capacity - source) / 2)
            if let right {
                for index in frame..<end {
                    left[index] = Float(ring[source]) / 32768
                    right[index] = Float(ring[source + 1]) / 32768
                    source += 2
                }
            } else {
                for index in frame..<end {
                    left[index] = (Float(ring[source]) / 32768 + Float(ring[source + 1]) / 32768) / 2
                    source += 2
                }
            }
            frame = end
            source = 0
        }
        if audible < frames {
            left.advanced(by: audible).update(repeating: 0, count: frames - audible)
            right?.advanced(by: audible).update(repeating: 0, count: frames - audible)
        }
        head = (head + available * 2) % Self.capacity
        count -= available * 2
        if available < frames { playing = false }
    }
}

/// Plays a `SoundBuffer` on the host's default output. The audio engine runs only while
/// there is something to play: `service` starts it and stops it again after a few
/// seconds of silence.
@MainActor
public final class SoundPlayer {
    public let buffer: SoundBuffer
    private let engine = AVAudioEngine()
    private var quietSince: TimeInterval?
    public private(set) var failure: String?

    public init(buffer: SoundBuffer) {
        self.buffer = buffer
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(SoundBuffer.rate), channels: 2) else {
            failure = "Could not create the stereo audio format."
            return
        }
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

    public var isRunning: Bool { engine.isRunning }

    /// Call regularly, at the display's refresh or so.
    public func service(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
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

    public func stop() {
        engine.stop()
        _ = buffer.take(frames: .max / 4)
    }
}
