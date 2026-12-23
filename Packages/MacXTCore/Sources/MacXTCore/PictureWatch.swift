// What of the guest's screen is shown, and when: a picture once it is finished, and only if it is
// another. From CLEANROOM_SPEC.md, 5.3 and 5.4.
// Manual: none; the machines show their video memory as it is, half drawn or not.

import Foundation
import MacXTMachine

/// Tells a picture that is being drawn from one that is finished. Positions are in instructions.
struct DrawingWatch {
    /// While something is drawn, the machine runs this many instructions between looks.
    static let lookEvery = 1_000
    /// This many instructions without a picture write: the drawing is finished.
    static let quietAfter = 10_000

    private(set) var isDrawing = false
    private var startedAt = 0, lastWrite = 0
    private var writes: Int
    /// How long, in instructions, a drawing may go on before it is shown unfinished: the first time,
    /// and from then on.
    private let patience: Int, interval: Int
    private var limit: Int

    init(writes: Int, patience: Int, interval: Int) {
        (self.writes, self.patience, self.interval) = (writes, patience, interval)
        limit = patience
    }

    /// The machine ran from `before` to `now`. True if a drawing is finished.
    mutating func ran(from before: Int, to now: Int, writes count: Int) -> Bool {
        if count != writes {
            (writes, lastWrite) = (count, now)
            if !isDrawing { (isDrawing, startedAt) = (true, before) }
            return false
        }
        guard isDrawing, now - lastWrite >= Self.quietAfter else { return false }
        isDrawing = false
        limit = patience
        return true
    }

    /// True if it has been drawn for so long that it is to be shown as it is, and often from now on.
    mutating func isOverdue(at now: Int) -> Bool {
        guard isDrawing, now - startedAt >= limit else { return false }
        isDrawing = false
        limit = interval
        return true
    }

    /// What there is was shown for another reason.
    mutating func wasShown() { isDrawing = false }

    /// What the machine draws from here is new, and its positions start again.
    mutating func restart() { self = DrawingWatch(writes: writes, patience: patience, interval: interval) }
}

/// Hides ROM diagnostics until the kernel has enabled translation and drawn a new picture.
struct StartupPicture {
    var waitingForKernel: Bool
    var waitingForDrawing = false
    var writes = 0

    var hidden: Bool { waitingForKernel || waitingForDrawing }

    mutating func observe(kernelRunning: Bool, videoWrites: Int) {
        if waitingForKernel {
            writes = videoWrites
            if kernelRunning { (waitingForKernel, waitingForDrawing) = (false, true) }
        } else if waitingForDrawing, videoWrites != writes {
            waitingForDrawing = false
        }
    }
}

/// The last picture taken from one of the machine's video memories.
struct ShownPicture {
    /// Bytes from the start of video memory that are on the screen: only these are compared and kept.
    private let count: Int
    private(set) var bytes: [UInt8]
    private var writes: Int

    init(count: Int, bytes: [UInt8], writes: Int) { (self.count, self.bytes, self.writes) = (count, bytes, writes) }

    /// The picture as it is now, if it is another. `memory` hands over video memory in place: taking the
    /// array would have the guest's next write copy all of it.
    mutating func take(writes now: Int, _ memory: ((UnsafeRawBufferPointer) -> [UInt8]?) -> [UInt8]?) -> [UInt8]? {
        guard now != writes else { return nil }
        writes = now
        let fresh = memory { [bytes, count] memory in
            let part = UnsafeRawBufferPointer(rebasing: memory.prefix(count))
            return bytes.withUnsafeBytes { memcmp($0.baseAddress, part.baseAddress, part.count) == 0 } ? nil : [UInt8](part)
        }
        if let fresh { bytes = fresh }
        return fresh
    }

    /// Something else is shown in its place, for a start.
    mutating func cover(with cover: [UInt8], writes now: Int) { (bytes, writes) = (cover, now) }
}
