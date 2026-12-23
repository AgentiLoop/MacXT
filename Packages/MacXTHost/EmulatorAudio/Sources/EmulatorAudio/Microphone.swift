// The Mac's microphone for the guest: open while the guest records, and never otherwise. From
// CLEANROOM_SPEC.md, Part 6.
// Manual: none; Mac-side recording through AVFoundation, no hardware modelled.
import AVFoundation
import os

/// Sound that comes in lumps, as the Mac hands it over (a tenth of a second at a time), and goes
/// out evenly, as the guest's converter takes it.
///
/// It begins to flow when a lump is waiting and a little more: then the next lump is there before the
/// last is used up. If one is not, it waits again, and for more: how unevenly the lumps come is the
/// Mac's affair. The Mac's clock and the guest's are not the same, and what they are apart adds up: if
/// too much waits the oldest is let go.
struct LumpySound {
    /// 20 ms at first, and 100 at most.
    static let firstMargin = 160, lastMargin = 800
    private var margin = firstMargin

    private var bytes: [UInt8] = []
    private var head = 0
    private var largestLump = 0
    private(set) var isFlowing = false

    var count: Int { bytes.count - head }
    private var lead: Int { largestLump + margin }

    mutating func append(_ lump: [UInt8]) {
        largestLump = max(largestLump, lump.count)
        bytes.removeFirst(head)
        head = 0
        bytes += lump
        if count > 2 * lead { head = count - lead }
        if count >= lead { isFlowing = true }
    }

    mutating func take(_ size: Int) -> [UInt8] {
        let piece = isFlowing ? bytes[head..<min(bytes.count, head + size)] : []
        head += piece.count
        if isFlowing, piece.count < size {
            isFlowing = false
            margin = min(margin * 3 / 2, Self.lastMargin)
        }
        return piece + [UInt8](repeating: Codec.silence, count: size - piece.count)
    }
}

/// An open microphone. It closes when it is let go of.
protocol OpenMicrophone: AnyObject {}

public final class Microphone: SoundSource, @unchecked Sendable {
    /// Opens one that hands its sound, encoded, to the closure, and calls the other when the Mac's
    /// input has changed and it has to be opened again.
    typealias Opener = @Sendable (_ sound: @escaping @Sendable ([UInt8]) -> Void, _ changed: @escaping @Sendable () -> Void) throws -> any OpenMicrophone
    /// Asks the user, if that has not been done, and answers.
    typealias Permission = @Sendable (_ answer: @escaping @Sendable (Bool) -> Void) -> Void

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// The microphone, touched on `queue` only: the Mac takes a fifth of a second to open one.
    private let queue = DispatchQueue(label: "MacXT microphone", qos: .userInitiated)
    private var open: (any OpenMicrophone)?
    private var isWanted = false, isAllowed: Bool, isAsking = false
    /// Which opening is the latest: an answer or a sound that belongs to another comes too late.
    private var turn = 0

    private let sound = OSAllocatedUnfairLock(initialState: LumpySound())
    private let problem = OSAllocatedUnfairLock<String?>(initialState: nil)
    private let opener: Opener
    private let permission: Permission

    /// Why the guest records silence, if it records.
    public var failure: String? { problem.withLock { $0 } }

    public convenience init(isAllowed: Bool) {
        self.init(isAllowed: isAllowed, permission: Self.ask) { try MacMicrophone(sound: $0, changed: $1) }
    }

    init(isAllowed: Bool, permission: @escaping Permission, opener: @escaping Opener) {
        (self.isAllowed, self.permission, self.opener) = (isAllowed, permission, opener)
    }

    /// Whether the user lets the guest hear anything. Takes effect at once.
    public func allow(_ allowed: Bool) { queue.async { [self] in isAllowed = allowed; settleWish() } }
    public func begin() { queue.async { [self] in isWanted = true; settleWish() } }
    public func end() { queue.async { [self] in isWanted = false; settleWish() } }
    public func take(_ count: Int) -> [UInt8] { sound.withLock { $0.take(count) } }

    /// Whether it is open just now, when everything asked for so far has been done.
    var isOpen: Bool { queue.sync { open != nil } }

    /// Opens or closes it, as is wanted now.
    private func settleWish() {
        guard isWanted, isAllowed else { return close() }
        guard open == nil, !isAsking else { return }
        turn += 1
        isAsking = true
        let mine = turn
        permission { [weak self] granted in
            guard let self else { return }
            queue.async { self.openNow(mine, granted) }
        }
    }

    private func close() {
        turn += 1
        isAsking = false
        open = nil
        sound.withLock { $0 = LumpySound() }
        problem.withLock { $0 = nil }
    }

    private func openNow(_ mine: Int, _ granted: Bool) {
        guard mine == turn else { return }
        isAsking = false
        do {
            guard granted else { throw Failure("macOS does not let MacXT use the microphone (System Settings > Privacy & Security > Microphone)") }
            open = try opener({ [weak self] lump in
                self?.sound.withLock { $0.append(lump) }
            }, { [weak self] in
                guard let self else { return }
                queue.async { if mine == self.turn { self.close(); self.settleWish() } }
            })
            problem.withLock { $0 = nil }
        } catch {
            problem.withLock { $0 = "The NeXT records silence: " + error.localizedDescription }
        }
    }

    /// macOS ends a program that asks without saying why in its Info.plist, as MacXT without its
    /// application bundle would.
    private static func ask(_ answer: @escaping @Sendable (Bool) -> Void) {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        guard status == .notDetermined, Bundle.main.object(forInfoDictionaryKey: "NSMicrophoneUsageDescription") != nil else {
            return answer(status == .authorized)
        }
        AVCaptureDevice.requestAccess(for: .audio, completionHandler: answer)
    }
}

/// The Mac's present input.
private final class MacMicrophone: OpenMicrophone {
    private let engine = AVAudioEngine()
    private var observer: (any NSObjectProtocol)?

    init(sound: @escaping @Sendable ([UInt8]) -> Void, changed: @escaping @Sendable () -> Void) throws {
        let input = engine.inputNode, format = input.outputFormat(forBus: 0)
        guard let encoder = Codec.Encoder(from: format) else { throw Microphone.Failure("this Mac has no microphone") }
        nonisolated(unsafe) let mine = encoder      // the tap's thread is the only one to use it
        input.installTap(onBus: 0, bufferSize: AVAudioFrameCount(format.sampleRate / 50), format: format) { @Sendable buffer, _ in
            sound(mine.encode(buffer))
        }
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in changed() }
        try engine.start()
    }

    deinit {
        observer.map(NotificationCenter.default.removeObserver)
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
    }
}
