// Stereo queue and host playback from CLEANROOM_II.md, sections 4.1–4.4.
import AVFoundation
import Foundation

public final class SoundBuffer: @unchecked Sendable {
    public static let rate = 44_100
    public static let longestGap = rate / 4
    public struct Tally: Equatable, Sendable {
        public var rendered = 0
        public var missing = 0
        public var dropped = 0
        public init(rendered: Int = 0, missing: Int = 0, dropped: Int = 0) {
            self.rendered = rendered
            self.missing = missing
            self.dropped = dropped
        }
    }
    private let lock = NSLock()
    private var samples = [Int16](repeating: 0, count: rate * 2)
    private var head = 0
    private var count = 0
    private var muted = false
    private var playing = false
    private var appended = false
    private var gap: Int?
    private var totals = Tally()
    public init() {}
    public var isMuted: Bool {
        get { lock.lock(); defer { lock.unlock() }; return muted }
        set { lock.lock(); defer { lock.unlock() }; muted = newValue }
    }
    public var pendingFrames: Int {
        lock.lock(); defer { lock.unlock() }
        return count / 2
    }
    public var tally: Tally {
        lock.lock(); defer { lock.unlock() }
        return totals
    }
    public func append(_ input: [Int16]) {
        lock.lock(); defer { lock.unlock() }
        let kept = min(input.count, samples.count)
        let discarded = max(0, count + kept - samples.count)
        totals.dropped += (discarded + input.count - kept) / 2
        head = (head + discarded) % samples.count
        count -= discarded
        var tail = (head + count) % samples.count
        for sample in input.suffix(kept) {
            samples[tail] = sample
            tail += 1
            if tail == samples.count { tail = 0 }
        }
        count += kept
        appended = true
    }
    public func take(frames: Int) -> [Int16] {
        lock.lock(); defer { lock.unlock() }
        precondition(frames >= 0)
        let amount = min(frames * 2, count)
        var result = [Int16]()
        result.reserveCapacity(amount)
        for _ in 0..<amount { result.append(pop()) }
        return result
    }
    private func pop() -> Int16 {
        let value = samples[head]
        head += 1
        if head == samples.count { head = 0 }
        count -= 1
        return value
    }
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        lock.lock(); defer { lock.unlock() }
        precondition(frames >= 0)
        if !playing && (count >= 4410 || (count > 0 && !appended)) {
            playing = true
            if let gap { totals.missing += gap }
            gap = nil
        }
        appended = false
        let amount = playing ? min(frames, count / 2) : 0
        for index in 0..<amount {
            let l = Float(pop()) / 32768
            let r = Float(pop()) / 32768
            if let right {
                left[index] = muted ? 0 : l
                right[index] = muted ? 0 : r
            } else { left[index] = muted ? 0 : (l + r) / 2 }
        }
        for index in amount..<frames {
            left[index] = 0
            right?[index] = 0
        }
        totals.rendered += amount
        if amount < frames {
            let silence = frames - amount
            if playing { gap = silence <= Self.longestGap ? silence : nil }
            else if let previous = gap { gap = previous + silence <= Self.longestGap ? previous + silence : nil }
            playing = false
        }
    }
}

@MainActor
public final class SoundPlayer {
    public let buffer: SoundBuffer
    public private(set) var failure: String?
    private let engine = AVAudioEngine()
    private var quietSince: TimeInterval?
    public init(buffer: SoundBuffer) {
        self.buffer = buffer
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(SoundBuffer.rate), channels: 2) else {
            failure = "Could not create the stereo audio format."
            return
        }
        let source = AVAudioSourceNode(format: format) { @Sendable _, _, count, output in
            let channels = UnsafeMutableAudioBufferListPointer(output)
            if let first = channels.first?.mData {
                let second = channels.count > 1 ? channels[1].mData?.assumingMemoryBound(to: Float.self) : nil
                buffer.render(left: first.assumingMemoryBound(to: Float.self), right: second, frames: Int(count))
            }
            return 0
        }
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
    }
    public var isRunning: Bool { engine.isRunning }
    public func service(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if buffer.pendingFrames > 0 {
            quietSince = nil
            if !engine.isRunning && failure == nil {
                do { try engine.start() }
                catch { failure = error.localizedDescription }
            }
        } else if engine.isRunning {
            if quietSince == nil { quietSince = now }
            if now - quietSince! > 3 {
                engine.pause()
                quietSince = nil
            }
        }
    }
    public func stop() {
        engine.stop()
        _ = buffer.take(frames: SoundBuffer.rate)
    }
}
