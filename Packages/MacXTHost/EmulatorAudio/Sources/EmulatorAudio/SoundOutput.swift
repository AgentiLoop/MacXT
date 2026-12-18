// Stereo queue and host playback from CLEANROOM_II.md, sections 4.1–4.4.
// Manual: none; Mac-side playback through AVFoundation, no hardware modelled.
import AVFoundation
import Foundation
import os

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
    /// An unfair lock: no allocation or syscall when uncontended, and the audio thread
    /// donates its priority to the emulator thread if it has to wait for an `append`.
    private let lock = OSAllocatedUnfairLock()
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
        let capacity = samples.count
        let kept = min(input.count, capacity)
        let discarded = max(0, count + kept - capacity)
        totals.dropped += (discarded + input.count - kept) / 2
        head = (head + discarded) % capacity
        count -= discarded
        let tail = (head + count) % capacity
        // At most two block copies: up to the end of the ring, then from its start.
        input.withUnsafeBufferPointer { source in
            samples.withUnsafeMutableBufferPointer { ring in
                let from = source.baseAddress! + (input.count - kept)
                let first = min(kept, capacity - tail)
                (ring.baseAddress! + tail).update(from: from, count: first)
                ring.baseAddress!.update(from: from + first, count: kept - first)
            }
        }
        count += kept
        appended = true
    }
    public func take(frames: Int) -> [Int16] {
        lock.lock(); defer { lock.unlock() }
        precondition(frames >= 0)
        let amount = min(frames * 2, count)
        var result = [Int16](repeating: 0, count: amount)
        result.withUnsafeMutableBufferPointer { target in
            visit(amount) { segment, offset in
                (target.baseAddress! + offset).update(from: segment.baseAddress!, count: segment.count)
            }
        }
        return result
    }
    /// Removes the oldest `amount` samples, handing them over in at most two contiguous
    /// pieces with each piece's offset into the whole.
    private func visit(_ amount: Int, _ body: (UnsafeBufferPointer<Int16>, Int) -> Void) {
        let capacity = samples.count
        let first = min(amount, capacity - head)
        samples.withUnsafeBufferPointer { ring in
            body(UnsafeBufferPointer(rebasing: ring[head..<head + first]), 0)
            if amount > first { body(UnsafeBufferPointer(rebasing: ring[0..<amount - first]), first) }
        }
        head = (head + amount) % capacity
        count -= amount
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
        let scale: Float = muted ? 0 : 1.0 / 32768
        // Samples are interleaved left, right. An odd-sized append can leave a pair split
        // across the end of the ring, so the read position wraps per sample, not per piece.
        let capacity = samples.count
        samples.withUnsafeBufferPointer { ring in
            var at = head
            for index in 0..<amount {
                let l = Float(ring[at]) * scale
                at += 1; if at == capacity { at = 0 }
                let r = Float(ring[at]) * scale
                at += 1; if at == capacity { at = 0 }
                if let right {
                    left[index] = l
                    right[index] = r
                } else { left[index] = (l + r) / 2 }
            }
        }
        head = (head + amount * 2) % capacity
        count -= amount * 2
        if amount < frames {
            (left + amount).update(repeating: 0, count: frames - amount)
            right.map { ($0 + amount).update(repeating: 0, count: frames - amount) }
        }
        totals.rendered += amount
        if amount < frames {
            let silence = frames - amount
            if playing { gap = silence <= Self.longestGap ? silence : nil }
            else if let prior = gap { gap = prior + silence <= Self.longestGap ? prior + silence : nil }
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
