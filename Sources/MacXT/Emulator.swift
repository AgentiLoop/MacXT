// Clean-room emulation thread: pacing, input and media queues, finished-picture publication
// and guest-ejection counting, written from CLEANROOM_SPEC.md (Part 5) only.

import EmulatorAudio
import EmulatorMedia
import Foundation

/// Runs one machine on its own thread for the window app. The window sends input and
/// reads back the latest picture; nothing else touches the machine once `start` is called.
final class Emulator: @unchecked Sendable {
    enum Input: Sendable {
        case key(UInt8, modifiers: UInt8, down: Bool)
        case move(dx: Int, dy: Int)
        case button(left: Bool, down: Bool)
    }

    struct Snapshot: Sendable {
        /// Video memory as it was when the guest last finished drawing; see `run`.
        var video: [UInt8]
        /// The shown part of a NeXTdimension board's video memory, if one is installed,
        /// and whether the board has its display on.
        var dimension: [UInt8]?
        var dimensionEnabled = false
        /// True when the board's picture was the last of the two to change.
        var dimensionIsLatest = false
        /// Counts the pictures published: it changes only when `video` or `dimension` does.
        var frame = 0
        var instructions = 0
        var programCounter: UInt32 = 0
        var failure: String?
        /// True while the guest's system shuts down (`NeXTMachine.isShuttingDown`).
        var shuttingDown = false
        /// How often the guest has ejected each drive's medium.
        var ejections: [NeXTMachine.Drive: Int] = [:]
    }

    private let machine: NeXTMachine
    private let lock = NSLock()
    private var inputs: [Input] = []
    private var mediaChanges: [(NeXTMachine.Drive, Media?)] = []
    private var snapshot: Snapshot
    private var paused = false
    private var stopped = false
    private var realTime = false
    private var resetRequested = false
    /// The longest the guest may draw without a pause before a picture is taken anyway,
    /// in guest seconds. Host scheduling delays must not expose an unfinished drawing.
    /// It is longer than the guest takes to redraw a window it moves: measured with
    /// NeXTSTEP 3.3 on the color machine, one step of a 603 pixel wide window took up to
    /// 709,000 instructions, 0.11 seconds, and a window that fills the screen has four
    /// times the pixels. Set before `start`.
    var longestDrawing = 1.0
    /// A guest that still has not paused then, one that draws all the time, is shown this
    /// often, in guest seconds, until it does pause. Set before `start`.
    var drawingInterval = 0.1

    // The instruction budget per second at the selected virtual CPU/memory speed.
    private let rate: Double
    // One millisecond of guest time: the unit the thread runs or sleeps in.
    private let slice: Int
    // While the guest draws, the slice runs in pieces of this many instructions, and the
    // guest has finished drawing when it has not written video memory for `settled` of
    // them. Measured with NeXTSTEP 3.3 moving a window, on both machines: the pauses
    // within one redraw of the window lasted up to 8,250 instructions, the pause before
    // the next redraw 17,500 to 21,500, less when the pointer was drawn during it.
    private static let drawingPiece = 1000
    private static let settled = 10_000

    /// The sound the guest plays, for a `SoundPlayer`. While a sound plays the guest runs
    /// at the speed of a real machine whatever `limitsSpeed` says, so that it supplies
    /// the samples as fast as the host plays them.
    let sound = SoundBuffer()

    init(machine: NeXTMachine) {
        self.machine = machine
        rate = Double(machine.bus.instructionsPerSecond)
        slice = machine.bus.instructions(forMicroseconds: 1000)
        machine.bus.soundSink = sound
        snapshot = Snapshot(video: machine.bus.video, programCounter: machine.cpu.programCounter)
        published = machine.bus.video
        publishedWrites = machine.bus.videoWrites
        if let dimension = machine.bus.dimension {
            dimensionBytes = dimension.board.rowPixels * dimension.board.screen.height * 4
            publishedDimension = [UInt8](repeating: 0, count: dimensionBytes)
            snapshot.dimension = publishedDimension
        }
    }

    // The part of the board's video memory that is shown: 832 rows of 1152 pixels on
    // NeXT's own screen.
    private var dimensionBytes = 0
    /// Writes to either screen's video memory.
    private var pictureWrites: Int { machine.bus.videoWrites &+ (machine.bus.dimension?.board.vramWrites ?? 0) }

    func start() {
        let thread = Thread { [self] in run() }
        thread.name = "MacXT emulation"
        thread.stackSize = 8 << 20
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func send(_ input: Input) { lock.withLock { inputs.append(input) } }
    /// Puts `media` in `drive` in place of what is there, or with nil takes that out. The
    /// drive must be able to take it; see `SCSITarget.insert` and `Floppy.insert`.
    func insert(_ media: Media?, in drive: NeXTMachine.Drive) { lock.withLock { mediaChanges.append((drive, media)) } }
    func latest() -> Snapshot { lock.withLock { snapshot } }
    func stop() { lock.withLock { stopped = true } }
    func reset() { lock.withLock { resetRequested = true } }
    var isPaused: Bool {
        get { lock.withLock { paused } }
        set { lock.withLock { paused = newValue } }
    }
    /// When set, the guest runs no faster than its selected virtual speed. Otherwise it runs as fast
    /// as it can while it has work to do, and its time passes at the real rate while it waits.
    var limitsSpeed: Bool {
        get { lock.withLock { realTime } }
        set { lock.withLock { realTime = newValue } }
    }

    /// Runs the machine in slices. At real speed a slice runs only once the host clock has
    /// reached it and the thread sleeps until then, so it does not spin. The guest's idle
    /// loop is passed over, not executed (`NeXTMachine.run`), so a waiting guest costs
    /// little either way.
    ///
    /// The picture is not video memory at some moment of the display's choosing: the guest
    /// takes many milliseconds to redraw a window it moves, and a picture taken meanwhile
    /// shows part of the window in its new place and part in its old one. So a picture is
    /// taken each time the guest has finished drawing, and the window shows the newest.
    private func run() {
        var failure: String?
        var hostOrigin = ProcessInfo.processInfo.systemUptime
        var guestOrigin = machine.instructions
        var wasUnpaced = false
        var idleUntil = 0.0
        // Video memory was written since the last picture: guest instruction counts at
        // the first and latest writes. Host delays do not advance the drawing deadline.
        var drawing = false
        var drawingSince = 0
        var lastWrite = 0
        var seenWrites = pictureWrites
        // How long the guest may go on drawing before a picture is taken anyway.
        var drawingLimit = longestDrawing
        var statusAt = 0.0
        // Which drives hold a medium: one that is gone without the host's doing was
        // ejected by the guest.
        var loaded: [NeXTMachine.Drive: Bool] = [:]
        for drive in NeXTMachine.Drive.allCases { loaded[drive] = machine.hasMedia(in: drive) }
        while true {
            lock.lock()
            if stopped { lock.unlock(); return }
            let pending = inputs
            inputs.removeAll(keepingCapacity: true)
            let changes = mediaChanges
            mediaChanges.removeAll()
            let reset = resetRequested
            resetRequested = false
            let idle = paused
            let limited = realTime || machine.bus.soundOutputActive
            lock.unlock()

            for (drive, media) in changes {
                try? machine.insert(media, in: drive)
                loaded[drive] = machine.hasMedia(in: drive)
            }
            if reset {
                do { try machine.reset(); failure = nil } catch { failure = String(describing: error) }
                lastWrite = 0
                drawing = false
                seenWrites = pictureWrites
                drawingLimit = longestDrawing
            }
            if idle || failure != nil {
                // Stopped where it is: what video memory holds now is all there is to show.
                publish(failure, picture: true)
                drawing = false
                Thread.sleep(forTimeInterval: 0.02)
                hostOrigin = ProcessInfo.processInfo.systemUptime
                guestOrigin = machine.instructions
                continue
            }
            for input in pending {
                switch input {
                case .key(let code, let modifiers, let down): machine.key(code, modifiers: modifiers, down: down)
                case .move(let dx, let dy): machine.mouseMove(dx: dx, dy: dy)
                case .button(let left, let down): machine.mouseButton(left: left, down: down)
                }
            }
            let now = ProcessInfo.processInfo.systemUptime
            if drawing && Double(machine.instructions - drawingSince) / rate >= drawingLimit {
                publish(nil, picture: true)
                drawing = false
                drawingLimit = drawingInterval
            } else if now - statusAt >= 1.0 / 60 {
                publish(nil, picture: false)
                statusAt = now
            }
            let position = machine.instructions
            if reset || !limited || wasUnpaced {
                // Unpaced, or the count went back to zero: the pacing clock starts here.
                hostOrigin = now
                guestOrigin = position
                wasUnpaced = !limited
            }
            var target = guestOrigin + Int(max(0, now - hostOrigin) * rate)
            // Do not run unbounded catch-up work after the host or the thread was held up.
            let ahead = Int(rate * 0.03)
            if target > position + ahead {
                target = position + ahead
                guestOrigin = target
                hostOrigin = now
            }
            // Whole slices only.
            let count = slice
            if limited && position + count > target {
                Thread.sleep(forTimeInterval: min(0.002, Double(position + count - target) / rate))
                continue
            }
            let restBefore = machine.restInstructions
            while failure == nil && machine.instructions < position + count {
                let before = machine.instructions
                let piece = drawing ? min(Self.drawingPiece, position + count - before) : position + count - before
                do { try machine.run(instructions: piece, skippingIdle: true) } catch { failure = String(describing: error) }
                if failure == nil && machine.instructions == before { failure = "CPU stopped" }
                let writes = pictureWrites
                if writes != seenWrites {
                    seenWrites = writes
                    lastWrite = machine.instructions
                    if !drawing { drawing = true; drawingSince = before }
                } else if drawing && machine.instructions - lastWrite >= Self.settled {
                    publish(nil, picture: true)
                    drawing = false
                    drawingLimit = longestDrawing
                }
            }
            for drive in NeXTMachine.Drive.allCases where loaded[drive] == true && machine.hasMedia(in: drive) == false {
                loaded[drive] = false
                lock.withLock { snapshot.ejections[drive, default: 0] += 1 }
            }
            if !limited {
                // Unpaced, the time the guest spent waiting still passes at its real rate.
                // A sleep that ran late is made up for, by a few milliseconds at most.
                // (What the processor waited through while a NeXTdimension's i860 worked
                // is not such time: that work is done as fast as it can be, too.)
                idleUntil = max(idleUntil, now - 0.005) + Double(machine.restInstructions - restBefore) / rate
                let wait = idleUntil - ProcessInfo.processInfo.systemUptime
                if wait > 0.001 { Thread.sleep(forTimeInterval: wait) }
            }
        }
    }

    /// The video memory last published; touched only by the emulation thread.
    private var published: [UInt8]
    private var publishedWrites: Int
    private var publishedDimension: [UInt8] = []
    private var publishedDimensionWrites = 0
    private var publishedDimensionEnabled = false

    /// Publishes the machine's state and, with `picture`, video memory as it is now. That
    /// counts as a new picture only when it differs from the last: much of what a guest
    /// draws is the same pixels again.
    private func publish(_ failure: String?, picture: Bool) {
        var changed: [UInt8]?
        let writes = machine.bus.videoWrites
        if picture && writes != publishedWrites {
            publishedWrites = writes
            let video = machine.bus.video
            let differs = video.withUnsafeBytes { new in
                published.withUnsafeBytes { old in
                    old.count != new.count || memcmp(old.baseAddress, new.baseAddress, new.count) != 0
                }
            }
            if differs {
                published = video
                changed = video
            }
        }
        // The board's picture, the same way.
        var changedDimension: [UInt8]?
        var enabled = publishedDimensionEnabled
        if picture, let dimension = machine.bus.dimension {
            enabled = dimension.board.displayEnabled
            let boardWrites = dimension.board.vramWrites
            if boardWrites != publishedDimensionWrites {
                publishedDimensionWrites = boardWrites
                let differs = dimension.board.withVideoMemory { new in
                    publishedDimension.withUnsafeBytes { old in memcmp(old.baseAddress, new.baseAddress, old.count) != 0 }
                }
                if differs {
                    publishedDimension = dimension.board.withVideoMemory { Array($0.prefix(dimensionBytes)) }
                    changedDimension = publishedDimension
                }
            }
        }
        let enabledChanged = enabled != publishedDimensionEnabled
        publishedDimensionEnabled = enabled
        let instructions = machine.instructions, programCounter = machine.cpu.programCounter
        let shuttingDown = machine.isShuttingDown
        lock.withLock {
            if let changed {
                snapshot.video = changed
                snapshot.frame += 1
                snapshot.dimensionIsLatest = false
            }
            if let changedDimension {
                snapshot.dimension = changedDimension
                snapshot.dimensionIsLatest = true
            }
            if changedDimension != nil || enabledChanged {
                snapshot.dimensionEnabled = enabled
                snapshot.frame += 1
            }
            snapshot.instructions = instructions
            snapshot.programCounter = programCounter
            snapshot.failure = failure
            snapshot.shuttingDown = shuttingDown
        }
    }
}
