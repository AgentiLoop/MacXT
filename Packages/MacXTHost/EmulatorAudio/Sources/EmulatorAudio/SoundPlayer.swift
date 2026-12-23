// Playing a sound buffer on the Mac. From CLEANROOM_II.md, section 4.4.
// Manual: none; Mac-side playback through AVFoundation, no hardware modelled.
import AVFoundation
import Foundation
import os

/// What plays, once started, until it is paused or stops by itself: the Mac's engine stops when
/// its output changes, as when headphones are plugged in.
protocol PlaybackEngine: AnyObject {
    var isRunning: Bool { get }
    func start() throws
    func pause()
    func stop()
}

extension AVAudioEngine: PlaybackEngine {
    /// An engine whose sound is what `buffer` has.
    convenience init(playing buffer: SoundBuffer) throws {
        self.init()
        guard let format = AVAudioFormat(standardFormatWithSampleRate: Double(SoundBuffer.rate), channels: 2) else {
            throw SoundPlayer.Failure("Could not create the stereo audio format.")
        }
        let source = AVAudioSourceNode(format: format) { @Sendable _, _, count, output in
            // The Mac's audio thread: nothing here may wait or ask for memory.
            let channels = UnsafeMutableAudioBufferListPointer(output)
            func channel(_ number: Int) -> UnsafeMutablePointer<Float>? {
                number < channels.count ? channels[number].mData?.assumingMemoryBound(to: Float.self) : nil
            }
            if let left = channel(0) { buffer.render(left: left, right: channel(1), frames: Int(count)) }
            return 0
        }
        attach(source)
        connect(source, to: mainMixerNode, format: format)
    }
}

/// Keeps an engine running while there is sound.
///
/// The Mac takes 4 to 20 milliseconds to start or pause an engine and up to 200 to make the first
/// one. So all of that is done on a queue, in the order it was asked for, and the main thread, which
/// has a window to draw, never waits for it. The buffer holds the sound meanwhile.
@MainActor
public final class SoundPlayer {
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// The engine, touched on `queue` only.
    private final class Stage: @unchecked Sendable {
        let queue = DispatchQueue(label: "MacXT sound", qos: .userInitiated)
        let failure = OSAllocatedUnfairLock<String?>(initialState: nil)
        private let make: @Sendable () throws -> any PlaybackEngine
        private var engine: (any PlaybackEngine)?

        init(_ make: @escaping @Sendable () throws -> any PlaybackEngine) { self.make = make }

        func perform(_ action: @escaping @Sendable (Stage) throws -> Void) {
            queue.async { [self] in
                do { try action(self) } catch { failure.withLock { $0 = error.localizedDescription } }
            }
        }

        func prepare() throws { if engine == nil { engine = try make() } }
        func start() throws {
            try prepare()
            if engine?.isRunning == false { try engine?.start() }
            failure.withLock { $0 = nil }
        }
        func pause() { engine?.pause() }
        func stop() { engine?.stop() }
    }

    public let buffer: SoundBuffer
    /// Why the engine did not start when it was last tried; nil once it has.
    public var failure: String? { stage.failure.withLock { $0 } }
    /// The engine runs, or has been asked to.
    public var isRunning: Bool { wanted && failure == nil }

    /// While there is sound the engine is looked at so often, in case it has stopped by itself;
    /// one that would not start is tried again less often.
    static let checkInterval = 0.25, retryInterval = 5.0
    /// It is paused after so long without sound.
    static let patience = 3.0

    private let stage: Stage
    private var wanted = false
    private var nextCheck = -TimeInterval.infinity
    private var quietSince: TimeInterval?

    public convenience init(buffer: SoundBuffer) {
        self.init(buffer: buffer) { try AVAudioEngine(playing: buffer) }
    }

    init(buffer: SoundBuffer, engine: @escaping @Sendable () throws -> any PlaybackEngine) {
        self.buffer = buffer
        stage = Stage(engine)
        stage.perform { try $0.prepare() }
    }

    public func service(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if buffer.pendingFrames > 0 {
            quietSince = nil
            guard !wanted || now >= nextCheck else { return }
            nextCheck = now + (failure == nil ? Self.checkInterval : Self.retryInterval)
            wanted = true
            stage.perform { try $0.start() }
        } else if wanted {
            let since = quietSince ?? now
            quietSince = since
            guard now - since > Self.patience else { return }
            quietSince = nil
            wanted = false
            stage.perform { $0.pause() }
        }
    }

    public func stop() {
        wanted = false
        quietSince = nil
        stage.perform { $0.stop() }
        _ = buffer.take(frames: SoundBuffer.rate)
    }

    /// Returns when everything asked for so far has been done.
    func settle() { stage.queue.sync {} }
}
