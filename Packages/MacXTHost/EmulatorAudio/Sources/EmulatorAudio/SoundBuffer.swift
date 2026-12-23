// The guest's sound on its way from the emulation to the Mac's audio thread. From CLEANROOM_II.md,
// sections 4.1 to 4.3.
// Manual: none; Mac-side, no hardware modelled.
import os

/// When waiting sound is played, and which silence is a fault.
struct PlaybackRule {
    /// Frames that must wait before a sound begins, so that it is not cut off at once.
    static let lead = SoundBuffer.rate / 20

    private(set) var isPlaying = false
    /// More was appended since the audio thread last asked.
    private var isGrowing = false
    /// Frames of silence since a sound ran dry, while it may still go on.
    private var gap: Int?

    mutating func appended() { isGrowing = true }

    /// The audio thread asks, and `samples` are waiting. Answers the frames that turn out to have
    /// been missing inside a sound, now that it goes on.
    mutating func asked(waiting samples: Int) -> Int {
        defer { isGrowing = false }
        // A sound shorter than the lead plays once the guest has stopped adding to it.
        guard !isPlaying, samples >= Self.lead * 2 || (samples > 0 && !isGrowing) else { return 0 }
        isPlaying = true
        defer { gap = nil }
        return gap ?? 0
    }

    /// It got `frames` frames of silence. A silence that is too long was the end of the sound.
    mutating func fellSilent(for frames: Int) {
        guard frames > 0 else { return }
        gap = (isPlaying ? 0 : gap).map { $0 + frames }.flatMap { $0 <= SoundBuffer.longestGap ? $0 : nil }
        isPlaying = false
    }
}

/// At most the last second of the guest's sound. One thread appends while another plays.
public final class SoundBuffer: @unchecked Sendable {
    public static let rate = 44_100
    public static let longestGap = rate / 4

    /// Frames played, frames of silence inside a sound because the guest was late, and frames
    /// thrown away because the Mac was.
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

    private struct State {
        var ring = SampleRing(capacity: rate * 2)
        var rule = PlaybackRule()
        var tally = Tally()
        var isMuted = false
    }

    /// An unfair lock: no allocation or system call when nobody else has it, and the audio thread
    /// lends the emulation thread its priority if it has to wait for an `append`. Whoever has it
    /// copies a second of sound at most.
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    public init() {}
    deinit { state.withLockUnchecked { $0.ring.free() } }

    public var isMuted: Bool {
        get { state.withLockUnchecked { $0.isMuted } }
        set { state.withLockUnchecked { $0.isMuted = newValue } }
    }
    public var pendingFrames: Int { state.withLockUnchecked { $0.ring.count / 2 } }
    public var tally: Tally { state.withLockUnchecked { $0.tally } }

    public func append(_ samples: [Int16]) {
        samples.withUnsafeBufferPointer { samples in
            state.withLockUnchecked { state in
                state.tally.dropped += state.ring.append(samples) / 2
                state.rule.appended()
            }
        }
    }

    public func take(frames: Int) -> [Int16] {
        precondition(frames >= 0)
        return state.withLockUnchecked { $0.ring.take(atMost: frames * 2) }
    }

    /// The next `frames` frames for the Mac, silence where there are none.
    public func render(left: UnsafeMutablePointer<Float>, right: UnsafeMutablePointer<Float>?, frames: Int) {
        precondition(frames >= 0)
        let played = state.withLockUnchecked { state in
            state.tally.missing += state.rule.asked(waiting: state.ring.count)
            let playing = state.rule.isPlaying ? min(frames, state.ring.count / 2) : 0
            // What cannot be heard is taken all the same: time passes.
            let audible = state.isMuted ? 0 : playing
            if audible > 0 { state.ring.play(frames: audible, left: left, right: right) } else { state.ring.drop(frames: playing) }
            state.tally.rendered += playing
            state.rule.fellSilent(for: frames - playing)
            return audible
        }
        for channel in [left, right] { channel.map { ($0 + played).update(repeating: 0, count: frames - played) } }
    }
}
